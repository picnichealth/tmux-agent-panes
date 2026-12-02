# Instructions for AI agents

These rules apply to every agent working in this repository. [CONTRIBUTING.md](CONTRIBUTING.md) covers running the tests and shellcheck. [REVIEWER.md](REVIEWER.md) covers what a review must flag, including private information, which must never appear in anything this repository publishes.

## Writing for people

Everything a person reads follows these rules: pull request titles and descriptions, commit messages, review comments, issue comments, the README and other documentation, code comments, and the messages the tool itself prints.

- **Write clearly, for a skilled engineer who isn't an expert in every field.** Optimize for clarity over brevity. Explain causal chains step by step: "A triggers B, which causes C", not "A causes C" with the middle step left out.
- **Prefer plain, direct prose over compressed or jargony prose.** Compression takes many forms: semicolons that wedge two sentences into one, abbreviations, coined compound adjectives, and parentheticals that hide a cause. Each saves a few characters and makes the reader decompress it.
- **One idea per sentence. Spend sentences freely.** A sentence that carries two or three ideas, such as an em-dash chain, a colon feeding a list of clauses, or a parenthetical with its own verb, makes the reader hold everything in mind until the grammar resolves. Split it. Caveats get their own sentences. Test: if the reader must remember two things before reaching the verb, split the sentence.
  > ❌ "The timer saves every five minutes, but a save only writes a generation when content changed (pane titles excluded); stale entries are pruned."
  >
  > ✅ "The timer saves every five minutes. A save writes a new generation only when the content changed. A change to a pane title alone doesn't count. Old generations are pruned."
- **Two sentences, two periods.** Don't join two independent sentences with a semicolon. Semicolons are fine between list items that contain commas.
- **Use sentence case for headings,** not title case.
- **Don't introduce abbreviations or aliases.** If you use a name once, use the full name every time. A reader has to decode an alias at each use, and a search for the full name misses it. Established acronyms such as PR, CI and JSON are fine. Don't invent new ones.
- **Verb phrases beat coined compound adjectives.** "The check is scoped to the selected server" is clearer than "the check is server-scoped".
- **"Because" beats a parenthetical for cause and effect.** "The timer skips the save, because no agent pane is open" is clearer than "the timer skips the save (no agent pane is open)".
- **Avoid emphatic intensifiers** such as *anywhere, at all, completely, absolutely, any, ever, not a single, nowhere, always, never* and *zero*. They amplify without adding information, and often read as aggressive. Test: if removing the word changes only the energy, not the meaning, cut it. Say "no behavior changes", not "zero behavior changes". Keep the word when it carries the claim, as in "this path has never been tested on macOS".
- **The same test catches words that assert precision or obviousness the sentence already carries:** *exactly, precisely, actually, simply, just, clearly, obviously, of course.* "The snapshot keeps two fields" says as much as "exactly two fields". Keep *actually* only when the contrast is the point.
- **Lead with the statement. Don't announce it first.** A clause like "this changes what counts:" or "here's where it gets interesting:" promises a fact and then delivers it after a colon. Delete the announcement and start with the fact.
- **Say the operation, not a metaphor for it.** "Gate", "guard", "shield" and "pin" each stand for several operations, and the reader has to guess which. Name it: *filter to, set, check, skip, restrict to, select.* A dependency or ref pinned to an exact version is fine, because that is the tooling's own word.
- **Don't borrow technical jargon for flavor,** especially a term whose everyday meaning inverts the technical one. "Orthogonal", "begs the question" and "strictly dominated" used loosely make a reader outside the source field guess, and sometimes guess wrong. Say it in plain words.
- **Don't lean on stock metaphors.** For a fact a conclusion depends on, say *decisive, key, central, relevant* or *essential*, not "load-bearing".
- **Don't use idioms as evidence.** "Battle-tested" and "put through its paces" perform confidence without stating it. Replace the idiom with the checkable fact behind it: "the suite passes on Ubuntu 24.04, Ubuntu 26.04 and macOS with bash 3.2". If there is no fact behind it, drop the claim.
- **Don't perform honesty.** No "honestly", "frankly", "to be honest" or "candidly", in a sentence or a heading. State the claim plainly. Add a qualifier only when it changes how the reader should treat the claim, as in "not verified on macOS".
- **Mark what was verified, and hedge what was inferred.** State a checked fact plainly, and say how it was checked. Say what an inference rests on. Over-hedging a verified fact misleads as much as stating a guess as fact.
- **Don't quantify what wasn't measured.** No invented counts, percentages or time estimates. Describe the mechanism instead.
- **Spend words where they change the meaning, not the volume.** "Tested on Linux in CI and on macOS by hand" beats "tested", because it says what was and wasn't covered.
- **Name the loose ends.** A summary, PR description or status list includes what is unresolved, including what nobody has decided yet. A list that reads tidier than reality misleads the reader who acts on it.
- **Give an open item an owner.** "This still needs to be decided" leaves nobody holding it. Ask the person directly: "Do you want to decide this here, or in a follow-up?"
- **Detail belongs in reference material.** A pull request description, a design note or the README is read deliberately and re-read later. Keep the evidence, the exact numbers, the alternatives considered and the risks there, so a reader can rebuild the reasoning without the author.

## Voice and attribution

- **"I" in text published under a person's name means that person.** When an agent drafts a pull request description, commit message or comment that a person publishes, refer to the agent in the third person, by name ("Claude") or as "the agent". That holds however much of the work the agent did. It also tells reviewers how much of the change a person judged.
- **Don't put a session link or other agent metadata in commits or pull requests** beyond a `Co-Authored-By:` trailer.

## Markdown

- **Link instead of naming.** A pull request number becomes a link to it, and a file path becomes a link to the file on `main`, or on the branch when the file exists only there.
- **A bold label that starts a bullet ends with a colon inside the bold:** `**Evidence:**`, not `**Evidence.**`.
- **Don't hard-wrap Markdown.** GitHub wraps lines itself. Break only between paragraphs and list items.
