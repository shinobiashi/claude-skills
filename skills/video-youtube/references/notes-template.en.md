# YouTube — NN Name of the video (English)

Prepared YYYY-MM-DD for `path/to/the/joined.mp4` (length, version shown).
Paste the `text` blocks below into YouTube Studio. Everything else is a note.

## Title

One candidate per line, the recommended one first. Do not write the lengths here: `youtube.cjs check` counts them.

```text
[TITLE: product, platform, what the video shows]
[TITLE: a second candidate]
```

## Description

The first two or three lines are what shows above "more": say what the product is there.

```text
[INSERT one or two sentences: what it is and who it is for]

In this video:
• [INSERT one line per topic]

[INSERT requirements and limits worth knowing before buying]

Chapters
[CHAPTERS: paste the output of "youtube.cjs chapters", then edit the titles]

Get it here:
[PRODUCT URL]

Documentation:
[DOCUMENTATION URL]

#[INSERT hashtag] #[INSERT hashtag]
```

A line that cannot be filled in yet (a playlist that does not exist) stays out of the block. Write here what to add
and where:

- (none)

## Tags

```text
[INSERT tags, separated by commas]
```

## Pinned comment

```text
Get it here: [PRODUCT URL]
Docs: [DOCUMENTATION URL]
```

## Thumbnail

- Text (four words per line at most, large):
- Picture:
- Background:

## Playlist

- Name:
- Position of this video:

## Subtitles

Made with (run it again after every re-render):

```sh
node ~/.claude/skills/video-youtube/scripts/youtube.cjs srt <beats dir> <scenes dir> <out.srt> --video <joined.mp4>
```

## End screen

- Seconds after the last words, from the NOTE of `youtube.cjs chapters --video`:
- End screen (5 s or more are needed), or a card to the playlist at:
