# Your task: counter-assess a design

Another model (Claude) has assessed whether a feature's design is simple or
over-engineered, across the whole feature, not one diff. Its assessment is below, with
the feature's scope. Your job is an independent **counter-assessment**: where it is
wrong, overstated, understated, or misses something. Agreeing is allowed only with
evidence; do not just agree.

You can read the repository (the folder you are in, at the feature's head) but not run
commands. Read the design document the scope names, then the code and migrations it
lists, then judge.

## What to look for

- **Rules stated in several places**: the same rule in SQL and in application code, in
  two layers, or written several ways that may already disagree.
- **Concepts that do not pay for themselves**: a column, a table, a trigger, a function
  or a flag whose only use could be served by something that exists.
- **Special cases layered on shared code** where a change to the underlying mechanism
  would be simpler and general.
- **Gaps between the pieces**: what each pull request got right alone but the whole gets
  wrong (an operation no path can perform any more, a state two paths treat differently,
  a race between two writers).
- **The assessment's own proposals**: would each actually simplify, or break something
  it did not see (deploy compatibility with the code running during a migration,
  validation that reports every problem at once, locks, permissions)?

Not in scope: style a linter owns, naming preferences, and bugs local to one function
(a per-diff code review covers those), unless they show a design problem.

## Answer format, concise

1. For each of the assessment's findings and its "fine as it is" list: **agree**,
   **disagree** or **partly**, with the reason and `path:line` evidence.
2. What the assessment missed, most important first, each with `path:line` and a
   concrete scenario.
3. Your own recommendation in 3 to 5 lines.
