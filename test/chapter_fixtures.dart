import 'package:audiosubs_reader/book.dart';

ReaderBook chaptersFixture({String directory = '.'}) => ReaderBook(
  id: 'chapter-test',
  title: 'The wind in the willows',
  author: 'Kenneth Grahame',
  directory: directory,
  mediaUris: {
    for (final file in ['one.wav', 'two.wav'])
      file: Uri.parse('http://127.0.0.1:1/$file'),
  },
  blocks: [
    for (final (i, title) in [
      '',
      'River bank',
      'River bank',
      'An interlude',
      'The open road',
      'River bank',
      'Afterword',
    ].indexed)
      BookBlock(
        id: 'p$i',
        chapter: title,
        kind: 'p',
        runs: [
          BookRun(
            text: 'Page $i. A turn in the river, and a boat by the reeds.',
          ),
        ],
      ),
  ],
  tracks: const [
    AudioTrack(path: 'one.wav', title: 'Recording 1', durationMs: 10000),
    AudioTrack(path: 'two.wav', title: 'Recording 2', durationMs: 10000),
  ],
  cues: [
    for (final (i, track, ms) in [
      (1, 0, 2000),
      (2, 0, 4000),
      (2, 1, 0),
      (4, 1, 1000),
      (5, 1, 7000),
    ])
      BookCue(
        track: track,
        startMs: ms,
        endMs: ms + 700,
        blockId: 'p$i',
        start: 0,
        end: 4,
      ),
  ],
  alignment: const {},
);
