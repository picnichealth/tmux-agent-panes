# Instructions for AI agents

These rules apply to every agent working in this repository. [CONTRIBUTING.md](CONTRIBUTING.md) covers running the tests and shellcheck, and how to try a change by hand without touching your own tmux server, snapshots or timer. Read it before you run the tool outside the test suite. [REVIEWER.md](REVIEWER.md) covers what a review must flag, including private information, which must never appear in anything this repository publishes.

## Writing for people

Everything a person reads follows these rules: pull request titles and descriptions, commit messages, review comments, issue comments, the README and other documentation, code comments, and the messages the tool itself prints.

These rules are adapted from @benbuckman's writing guide, [`claude--voice.md`](https://github.com/benbuckman/benbuckman-claude-shared/blob/main/claude--voice.md) in [benbuckman/benbuckman-claude-shared](https://github.com/benbuckman/benbuckman-claude-shared), and from PicnicAI's internal style guide.

- **Write clearly, for a skilled engineer who isn't an expert in every field.** Optimize for clarity over brevity. Explain causal chains step by step: "A triggers B, which causes C."
- **Prefer plain, direct prose over compressed or jargony prose.** Compression takes many forms: semicolons that wedge two sentences into one, abbreviations, coined compound adjectives, and parentheticals that hide a cause. Each saves a few characters and makes the reader decompress it.
- **Put one idea in each sentence, and spend sentences freely.** Some sentences pack two or three ideas into one. Common forms are an em-dash chain, a colon feeding a list of clauses, and a parenthetical with its own verb. Each one makes the reader hold everything in mind until the grammar resolves. Split such a sentence. Caveats get their own sentences. Test: if the reader must remember two things before reaching the verb, split the sentence.
  > ❌ "Per-criterion confidence is a spectrum, so gate actions on the grade rather than on explicit-vs-implicit: high-confidence criteria can drive decisions; low-confidence (`inferred`) ones only produce a 'confirm?' comment."
  >
  > ✅ "Treat explicitness as a confidence grade, not a binary. High-confidence criteria can drive decisions. Low-confidence ones should only produce a comment that asks a human to confirm."
- **Don't join two independent sentences with a semicolon.** Use a period: "The fix shipped in PR 123. This PR extends it to push events." Semicolons are fine between list items that contain commas.
- **Use sentence case for headings,** not title case.
- **Don't introduce abbreviations or aliases.** If you use a name once, use the full name every time. A reader has to decode an alias at each use, and a search for the full name misses it. Established acronyms such as PR, CI and JSON are fine. Don't invent new ones.
- **Use verb phrases, not coined compound adjectives.** "The new job is scoped to push events" is better than "the new job is event-scoped". "Capturing rendered HTML and text bodies" is better than "body capture (rendered HTML/text)".
- **"Because" beats a parenthetical for cause and effect.** "PRs continue to operate as they do today, because every PR rebuilds the `main` baseline" is better than "PRs continue to operate as they do today (every PR rebuilds the `main` baseline)".
- **Avoid emphatic intensifiers** such as *anywhere, at all, completely, absolutely, any, ever, not a single, nowhere, always, never* and *zero*. They amplify without adding information, and often read as aggressive. Test: if removing the word changes only the energy, not the meaning, cut it. Say "no backend changes", not "zero backend changes". Keep the word when it carries the claim, as in "this endpoint has **never** returned 200", a claim about its whole history.
- **The same test catches words that assert precision or obviousness the sentence already carries:** *exactly, precisely, actually, simply, just, clearly, obviously, of course.* Keep *actually* only when the contrast is the point.
- **Lead with the statement. Don't announce it first.** A clause like "narrows what counts", "changes the picture" or "is where it gets interesting" promises a fact and then delivers it after a colon or a dash. Delete the announcement and start with the fact.
  > ❌ "The new retry setting narrows what counts: an upload now fails only after three attempts."
  >
  > ✅ "With the new retry setting, an upload fails only after three attempts."
- **Say the operation, not a metaphor for it.** "Pin" stands for several verbs, and the reader has to guess which: "the query pins `user_id`" (filters to one user), "pin `createdAt`" (sets it), "the test pins that every foreign key has an index" (checks), "`ownerOnly` pins this to the author's own drafts" (restricts). Name the operation: *filter to, set, check, restrict to, fix at.* "Gate", "guard", "block" and "shield" have the same problem. A dependency or ref pinned to an exact version is fine, because that is the tooling's own word.
  > ❌ "A read that pins one `user_id` and then an order is also wrong."
  >
  > ✅ "A query that filters to one `user_id` and one order is also wrong."
- **Don't borrow technical jargon for flavor,** especially a term whose everyday meaning inverts the technical one. "Strictly dominated" is game theory's term for the option that loses on every axis. Said of a rejected option, it sounds as if that option won. Say "worse on every axis, so never a contender". "Orthogonal", "begs the question" and "necessary and sufficient" used loosely cause the same trouble.
- **Don't lean on stock metaphors.** For a fact a conclusion depends on, say *decisive, key, central, relevant* or *essential*, not "load-bearing".
- **Don't use idioms as evidence.** "Validated in anger", "battle-tested" and "put through its paces" perform confidence without stating it. Replace the idiom with the checkable fact behind it: "validated in anger" becomes "140 agents returned objects that conformed to these schemas". If there is no fact behind it, drop the claim.
- **Don't perform honesty.** No "honestly", "frankly", "to be honest" or "candidly", in a sentence or a heading. State the claim plainly. Add a qualifier only when it changes how the reader should treat the claim, as in "I haven't verified this."
- **Mark what was verified, and hedge what was inferred.** State a checked fact plainly, and say how it was checked. Say what an inference rests on. Over-hedging a verified fact misleads as much as stating a guess as fact.
- **Don't quantify what wasn't measured.** No invented counts, percentages or time estimates. Describe the mechanism instead, such as "run a migration that flips one column".
- **Spend words where they change the meaning, not the volume.** "Proven on staging against their UAT environment" beats "proven against UAT": there are two environments with two owners, and the short version blurs which is which.
- **Name the loose ends.** A summary, PR description or status list includes what is unresolved, including what nobody has decided yet. A list that reads tidier than reality misleads the reader who acts on it.
- **Give an open item an owner.** "We need to work out who owns it" leaves nobody holding it. Ask the person: "Do you want to do this, or should I?"
- **Detail belongs in reference material.** A pull request description or a design note is read deliberately and re-read later. Keep the evidence, the exact numbers, the alternatives considered and the risks there, so a reader can rebuild the reasoning without the author.

## Voice and attribution

- **"I" in text published under a person's name means that person.** When an agent drafts a pull request description, commit message or comment that a person publishes, refer to the agent in the third person, by name ("Claude") or as "the agent". That holds however much of the work the agent did. It also tells reviewers how much of the change a person judged.
- **Don't put a session link or other agent metadata in commits or pull requests** beyond a `Co-Authored-By:` trailer.

## Markdown

- **Link instead of naming.** A pull request number becomes a link to it, and a file path becomes a link to the file on `main`, or on the branch when the file exists only there.
- **A short bold label that starts a bullet ends with a colon inside the bold:** `**Evidence:**`, not `**Evidence.**`. A bold sentence that starts a bullet ends with a period, or with a colon when an example or a list follows it.
- **Don't hard-wrap Markdown.** GitHub wraps lines itself. Break only between paragraphs and list items.
