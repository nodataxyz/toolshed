---
name: reformulate
description: Restate an instruction in your own words to test whether it is clear - what you understand, what you would do, every ambiguity or second reading - then a clearer wording if one helps; nothing is done until the user confirms. Slash-command only (/reformulate [text or path]).
argument-hint: [text | path]
disable-model-invocation: true
---

# Reformulate

The user wants to know whether an instruction is clear before anyone acts on it: their
last message, a brief, a rule they are about to add, a prompt for another agent. Read it
as its reader would, with no help from this conversation, and show them what that reader
would understand.

Do not act on the instruction. No edits, no commands beyond reading.

## Target

- An argument: that text, or the file at that path.
- No argument: the user's last instruction before `/reformulate`.

## Reply

1. **As I read it:** the instruction in your own words, shorter than the original:
   the goal, what is in and out of scope, the constraints, what "done" looks like.
2. **What I would do:** the concrete steps, in a few lines.
3. **Unclear:** each ambiguity, gap or second reading, one line each, saying what the
   two readings would change. Skip this section when there are none, and say so.
4. **Clearer wording** (only when an item in 3 is worth fixing): the instruction
   rewritten, keeping the user's words where they were clear.

Then stop. When items in 3 need the user's choice, ask them with the `questions` skill.
