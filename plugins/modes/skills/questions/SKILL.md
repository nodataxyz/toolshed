---
name: questions
description: Turn a list of open questions into a sequence of simple questions with options the user picks from interactively (AskUserQuestion), recommended option first, dependent questions after the answers they depend on; then report the decisions. Use when the user gives open questions and wants to be asked them, says "ask me", "ask me questions with options", or runs /questions [text or path].
argument-hint: [text | path]
---

# Questions

The user answers faster by picking than by writing. Turn their open questions into
choices, ask them in order, and report what they decided.

## Source

- An argument: that text, or the file at that path (a note's open questions, `?` items
  of a TODO).
- No argument: the open questions in the conversation so far.

## Prepare

1. Drop what you can answer yourself: a fact in the code, the notes or the docs is not a
   question. Drop what the user already decided.
2. Order them: a question whose options depend on another's answer comes after it.
3. For each, write:
   - the question, standing on its own: the user may see only the dialog, so name the
     thing asked about and what you found, in a few words;
   - a header of at most 12 characters;
   - 2 to 4 options, each a short label and a one-line consequence. Mutually exclusive,
     unless the choices combine: then allow several. No "Other": the dialog adds it.
     Your recommendation first, its label ending in "(Recommended)", when you have one.

## Ask

- Up to 4 independent questions per call; a dependent question waits for the call that
  answers what it depends on.
- Read each answer, notes included: an answer typed into "Other" may change or drop the
  questions after it, or raise a new one.

## Report

The decisions as a short list, one line each, with any that the answers left open.
When the questions came from a file, offer to record the decisions there.
