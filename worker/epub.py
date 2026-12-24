"""Read EPUB spine content without extracting untrusted ZIP members."""
from __future__ import annotations

from dataclasses import dataclass
import base64
import hashlib
import posixpath
import re
import stat
from pathlib import Path
from urllib.parse import unquote, urlsplit
import xml.etree.ElementTree as ET
import zipfile

from bs4 import BeautifulSoup, NavigableString, Tag


class EpubError(ValueError):
    pass


@dataclass
class Ebook:
    title: str
    author: str
    blocks: list[dict]
    images: dict[str, bytes]
    warnings: list[str]
    language: str = ""


def member_path(name: str) -> str:
    """ZIP entry names are not filesystem paths, even on Windows."""
    if not name or "\\" in name or "\x00" in name or ":" in name or name.startswith("/"):
        raise EpubError(f"Unsafe EPUB member: {name!r}")
    parts = name.rstrip("/").split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise EpubError(f"Unsafe EPUB member: {name!r}")
    return "/".join(parts)


def resolve_reference(base: str, reference: str) -> str:
    parsed = urlsplit(reference)
    if parsed.scheme or parsed.netloc:
        raise EpubError(f"External EPUB resource is not allowed: {reference!r}")
    decoded = unquote(parsed.path)
    if "\\" in decoded or "\x00" in decoded or ":" in decoded or decoded.startswith("/"):
        raise EpubError(f"Unsafe EPUB reference: {reference!r}")
    parts = base.split("/")[:-1]
    for part in decoded.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if not parts:
                raise EpubError(f"EPUB reference escapes archive: {reference!r}")
            parts.pop()
        else:
            parts.append(part)
    return member_path("/".join(parts))


class SafeArchive:
    def __init__(self, path: Path):
        self.archive = zipfile.ZipFile(path)
        try:
            entries = self.archive.infolist()
            if len(entries) > 20000:
                raise EpubError("EPUB has too many ZIP entries")
            self.entries = {}
            expanded = 0
            for info in entries:
                name = member_path(info.filename)
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode) or info.flag_bits & 1:
                    raise EpubError("Encrypted or symbolic-link EPUB members are not supported")
                if info.is_dir():
                    continue
                if name in self.entries:
                    raise EpubError(f"Duplicate EPUB member: {name}")
                expanded += info.file_size
                if info.file_size > 128 * 1024 * 1024 or expanded > 512 * 1024 * 1024:
                    raise EpubError("EPUB uncompressed size exceeds safety limit")
                if info.file_size > 1024 * 1024 and info.file_size > max(info.compress_size, 1) * 1000:
                    raise EpubError("EPUB ZIP compression ratio exceeds safety limit")
                self.entries[name] = info
        except Exception:
            self.archive.close()
            raise

    def read(self, name: str) -> bytes:
        if name not in self.entries:
            raise EpubError(f"Missing EPUB resource: {name}")
        return self.archive.read(self.entries[name])

    def close(self):
        self.archive.close()


def xml(data: bytes) -> ET.Element:
    if re.search(br"<!\s*(DOCTYPE|ENTITY)", data, re.I):
        raise EpubError("XML entities and document type declarations are not allowed in EPUB metadata")
    return ET.fromstring(data)


def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def chapter_labels(archive: SafeArchive, package_path: str, package: ET.Element,
                   manifest: dict[str, ET.Element], warnings: list[str]) -> dict[str, dict[str, str]]:
    """Index chapter titles by spine document and optional fragment, in TOC priority order."""
    labels: dict[str, dict[str, str]] = {}
    toc_id = next((node.get("toc") for node in package if local_name(node.tag) == "spine"), None)
    nav = next((item for item in manifest.values() if "nav" in item.get("properties", "").split()), None)
    ncx = manifest.get(toc_id) if toc_id else None
    if ncx is None:
        ncx = next((item for item in manifest.values()
                    if item.get("media-type") == "application/x-dtbncx+xml"), None)

    def add(base: str, href: str, label: str):
        label = " ".join(label.split())
        if not href or not label:
            return
        try:
            link = urlsplit(href)
            document = base if href.startswith("#") else resolve_reference(base, href)
        except ValueError:
            return  # Ignore external, malformed or escaping links in optional navigation.
        if document in archive.entries:
            labels.setdefault(document, {}).setdefault(unquote(link.fragment), label)

    for item in (nav, ncx):
        if item is None:
            continue
        try:
            path = resolve_reference(package_path, item.get("href", ""))
            data = archive.read(path)
            if item is nav:
                soup = BeautifulSoup(data, "html.parser")
                for section in soup.find_all("nav"):
                    if ("toc" in section.get("epub:type", "").split()
                            or "doc-toc" in section.get("role", "").split()):
                        for link in section.find_all("a", href=True):
                            add(path, link["href"], link.get_text(" ", strip=True))
            else:
                # Older NCX files commonly name the public DTD. Discard the
                # reference without resolving it. Internal subsets stay forbidden.
                data = re.sub(br"""<!DOCTYPE\s+ncx\s+PUBLIC\s+["'][^"'<>\[\]]+["']\s+["'][^"'<>\[\]]+["']\s*>""",
                              b"", data, count=1, flags=re.I)
                for point in xml(data).findall(".//{*}navPoint"):
                    content = point.find("{*}content")
                    text = point.find("{*}navLabel/{*}text")
                    if content is not None and text is not None:
                        add(path, content.get("src", ""), "".join(text.itertext()))
        except (ValueError, ET.ParseError):
            warnings.append("Could not read an EPUB table of contents. Using available chapter labels.")
        if labels:
            break  # EPUB 3 navigation takes precedence over the compatibility NCX.
    return labels


def rasterize_svg(data: bytes, document: str, archive: SafeArchive) -> bytes:
    """Rasterize vectors without filesystem/network resource resolution."""
    import resvg_py
    root = xml(data)
    for element in root.iter():
        if local_name(element.tag) in ("script", "foreignObject"):
            raise EpubError(f"Executable SVG content is not supported: {document}")
        for attribute, value in list(element.attrib.items()):
            if local_name(attribute).lower().startswith("on") or local_name(attribute) == "base":
                del element.attrib[attribute]
            elif local_name(attribute) == "href" and value and not value.startswith("#"):
                if value.startswith("data:"):
                    if not re.match(r"data:image/(?:png|jpeg|gif|webp);base64,", value, re.I):
                        raise EpubError(f"Unsupported SVG data reference: {document}")
                else:
                    resource = resolve_reference(document, value)
                    extension = posixpath.splitext(resource)[1].lower()
                    mime = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
                            ".gif": "image/gif", ".webp": "image/webp"}.get(extension)
                    if mime is None:
                        raise EpubError(f"SVG references a non-raster resource: {resource}")
                    element.attrib[attribute] = "data:" + mime + ";base64," + base64.b64encode(archive.read(resource)).decode("ascii")
        css = " ".join(element.attrib.values()) + ((element.text or "") if local_name(element.tag) == "style" else "")
        css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
        if "\\" in css:
            raise EpubError(f"Escaped SVG resource declarations are not supported: {document}")
        if re.search(r"@import", css, re.I):
            raise EpubError(f"External SVG stylesheets are not supported: {document}")
        for reference in re.findall(r"url\s*\(([^)]*)\)", css, re.I):
            if not reference.strip(" \t\r\n'\"").startswith("#"):
                raise EpubError(f"External SVG CSS resource is not supported: {document}")
    # Fixed bounds prevent malicious SVG dimensions from allocating giant bitmaps.
    return resvg_py.svg_to_bytes(svg_string=ET.tostring(root, encoding="unicode"),
                                 width=1600, height=1600, log_information=False)


def read_epub(path: Path) -> Ebook:
    archive = SafeArchive(path)
    try:
        container = xml(archive.read("META-INF/container.xml"))
        rootfiles = [node for node in container.iter() if local_name(node.tag) == "rootfile"]
        if not rootfiles:
            raise EpubError("EPUB container has no package document")
        package_path = member_path(rootfiles[0].attrib.get("full-path", ""))
        package = xml(archive.read(package_path))
        metadata = next((node for node in package if local_name(node.tag) == "metadata"), None)
        def metadata_text(name: str) -> str:
            return "; ".join("".join(node.itertext()).strip() for node in (metadata if metadata is not None else [])
                             if local_name(node.tag) == name and "".join(node.itertext()).strip())
        title = metadata_text("title") or path.stem
        author = metadata_text("creator")
        manifest = {node.attrib["id"]: node for node in package.iter()
                    if local_name(node.tag) == "item" and "id" in node.attrib}
        spine = [node for node in package.iter() if local_name(node.tag) == "itemref"
                 and node.attrib.get("linear", "yes") != "no"]
        if not spine:
            raise EpubError("EPUB has no readable spine")
        if any(node.attrib.get("media-type") == "application/vnd.adobe.adept+xml" for node in manifest.values()):
            raise EpubError("DRM-protected EPUB is not supported")
        blocks: list[dict] = []
        images: dict[str, bytes] = {}
        warnings: list[str] = []
        image_paths: dict[str, str | None] = {}
        labels = chapter_labels(archive, package_path, package, manifest, warnings)
        chapter = "Beginning"

        def image(source: str, document: str, alt: str):
            resource = resolve_reference(document, source)
            if resource not in image_paths:
                data = archive.read(resource)
                extension = posixpath.splitext(resource)[1].lower()
                if extension == ".svg":
                    data = rasterize_svg(data, resource, archive)
                    extension = ".png"
                # Store native-decoder-compatible raster assets on both platforms.
                if extension not in (".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp"):
                    warnings.append(f"Unsupported image format omitted: {resource}")
                    image_paths[resource] = None
                else:
                    target = "images/" + hashlib.sha256(data).hexdigest() + extension
                    images[target] = data
                    image_paths[resource] = target
            target = image_paths[resource]
            if target:
                blocks.append({"id": f"b{len(blocks):06d}", "chapter": chapter, "kind": "image",
                               "runs": [{"text": alt, "bold": False, "italic": False, "underline": False}] if alt else [],
                               "image": target})
            elif alt:
                blocks.append({"id": f"b{len(blocks):06d}", "chapter": chapter, "kind": "p",
                               "runs": [{"text": alt, "bold": False, "italic": True, "underline": False}]})

        for number, itemref in enumerate(spine, 1):
            item = manifest.get(itemref.attrib.get("idref", ""))
            if item is None:
                raise EpubError("EPUB spine refers to an unknown manifest item")
            document = resolve_reference(package_path, item.attrib.get("href", ""))
            if item.attrib.get("media-type") not in ("application/xhtml+xml", "text/html"):
                warnings.append(f"Non-HTML spine item omitted: {document}")
                continue
            soup = BeautifulSoup(archive.read(document), "html.parser")
            body = soup.find("body") or soup
            targets = labels.get(document, {})
            first_heading = body.find(["h1", "h2", "h3", "h4", "h5", "h6"])
            heading = first_heading.get_text(" ", strip=True) if first_heading else ""
            # Unlisted HTML files often continue a chapter split across files.
            chapter = targets.get("") or heading or (chapter if labels else f"Section {number}")
            pending: list[dict] = []
            current_kind = "p"
            block_tags = {"p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li", "div", "section", "article", "ul", "ol", "table", "tr", "td", "figure", "figcaption", "pre", "hr"}

            def append_text(text: str, style: tuple[bool, bool, bool]):
                text = re.sub(r"\s+", " ", text)
                if pending and pending[-1]["text"].endswith((" ", "\n")):
                    text = text.lstrip()
                if not text:
                    return
                run = {"text": text, "bold": style[0], "italic": style[1], "underline": style[2]}
                if pending and all(pending[-1][key] == run[key] for key in ("bold", "italic", "underline")):
                    pending[-1]["text"] += text
                else:
                    pending.append(run)

            def flush():
                nonlocal pending
                while pending and not pending[0]["text"].lstrip():
                    pending.pop(0)
                while pending and not pending[-1]["text"].rstrip():
                    pending.pop()
                if pending:
                    pending[0]["text"] = pending[0]["text"].lstrip()
                    pending[-1]["text"] = pending[-1]["text"].rstrip()
                    blocks.append({"id": f"b{len(blocks):06d}", "chapter": chapter,
                                   "kind": current_kind, "runs": pending})
                pending = []

            def walk(node, style=(False, False, False), inherited_kind="p"):
                nonlocal current_kind, chapter
                if isinstance(node, NavigableString):
                    # Comments and processing instructions are not visible book text.
                    if type(node) is NavigableString:
                        append_text(str(node), style)
                    return
                if not isinstance(node, Tag):
                    return
                name = node.name.lower().split(":")[-1]
                if name in ("script", "style", "head", "noscript") or node.has_attr("hidden") or node.get("aria-hidden") == "true":
                    return
                css = node.get("style", "").lower()
                if re.search(r"(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)", css):
                    return
                anchor = node.get("id") or (node.get("name") if name == "a" else None)
                if anchor and anchor in targets and targets[anchor] != chapter:
                    flush()
                    chapter = targets[anchor]
                styled = (style[0] or name in ("b", "strong") or bool(re.search(r"font-weight\s*:\s*(?:bold|[6-9]00)", css)),
                          style[1] or name in ("i", "em", "cite") or "font-style:italic" in css.replace(" ", ""),
                          style[2] or name == "u" or bool(re.search(r"text-decoration(?:-line)?\s*:[^;]*underline", css)))
                if name in ("img", "image"):
                    flush()
                    source = node.get("src") or node.get("href") or node.get("xlink:href")
                    if source:
                        image(source, document, node.get("alt", ""))
                    return
                if name == "br":
                    if pending:
                        pending[-1]["text"] = pending[-1]["text"].rstrip() + "\n"
                    return
                boundary = name in block_tags
                kind = name if name in ("p", "h1", "h2", "h3", "blockquote", "li") else ("h3" if name in ("h4", "h5", "h6") else inherited_kind)
                # A paragraph nested in a list/quote retains the enclosing semantic type.
                if name == "p" and inherited_kind in ("li", "blockquote"):
                    kind = inherited_kind
                if boundary:
                    flush()
                    current_kind = kind
                for child in node.children:
                    walk(child, styled, kind if boundary else inherited_kind)
                if boundary:
                    flush()
                    current_kind = inherited_kind

            walk(body)
            flush()
        if not blocks:
            raise EpubError("EPUB contains no supported readable content")
        return Ebook(title, author, blocks, images, warnings, metadata_text("language").split(";")[0].strip())
    finally:
        archive.close()
