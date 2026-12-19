# Content flow

How a page of Dew's documentation is laid out, for a reader who scans before
reading. These rules cover structure only. How each sentence is worded is
voice's.

## The opening

- The front matter `description` says what the reader gets, in one sentence of
  at most 12 words. The title is the front matter `title`; the body has no H1.
- Title a task in the imperative, "Store settings between runs", a concept with
  a noun, "Surfaces", and a reference page with the name of the thing.
- Open with prose before the first heading: a paragraph or two that says what
  the subject is and what the reader will have at the end.

## Headings

- A heading is a label for what the section holds, not the section's
  conclusion. Two or three words is usual; five is the most.
- Put any claim in the section's first sentence instead of its heading.
- Sentence case, no sentence punctuation, no question, and no numbers typed by
  hand. A task page sets `steps: true` and its H2s become numbered steps.
- Keep the outline shallow: H2 for sections, H3 under them, H4 rarely.
- Sections are separated by headings, never by horizontal rules.

## Order

- What a thing is and how to use it come first. A page never opens on why it is
  designed as it is, and has no section that defends a design.
- A section holds enough to stand alone, usually a few paragraphs. Merge
  sections too thin to read on their own; split one that covers two topics.

## Lists, tables, code and callouts

- Teach the files. An applet is a directory, and its layout and the contents of
  its files are the instruction. A command is one way to run what the files
  describe.
- Four or more parallel items become a list, one item per line, rather than a
  sentence of commas.
- Options that each have several attributes become a table.
- A code block follows the sentence that says what it does, and the sentence
  after it says what the reader now has. Every fence names its language. A
  directory layout is a fence marked `tree`.
- What a reader must not miss goes in a callout, in GitHub's alert syntax:
  `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]` or `> [!CAUTION]`.
  Keep callouts for that, so they stay noticed.
