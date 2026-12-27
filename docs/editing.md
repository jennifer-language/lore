# Editing together

## The edit form

**Edit**, at the foot of a page, opens its text. Below the text:

- **Preview** shows the page as it would look, without saving, and the
  format's warnings (an unknown directive, a broken table). With
  JavaScript the preview also follows the text as you type.
- **Save** makes a new revision. A text with warnings asks once more
  (**Save anyway**): a half-written page is normal in a wiki. A text equal
  to the current one is not saved.
- **Format** converts the text to another format when you preview or save.
  What the new format cannot hold is listed first, and nothing is saved
  until you look at the converted text and save again.

The page and the form say who else has the form open ("ann is editing this
page"), so you can talk before your changes meet. Readers who are not
signed in only learn that someone is editing.

## When someone saved first

The form remembers the revision you started from. If someone saved the page
in the meantime, your save is refused rather than written over theirs: the
form comes back with your text, and their current text beside it, so you can
combine them and save again.

If your sign-in ended while you were editing, the text comes back too: sign
in again in another tab, then save from the form you still have.

## History, restore, move, delete

- **History** lists every revision with its time, comment and size; who
  saved each is shown to signed-in readers. Any older revision can be
  viewed, and **Restore** saves its text as a new revision.
- **Move** renames a page. Its history goes with it, and the old name sends
  readers on to the new one, so links to it keep working. A page with
  subpages can move **with its subpages**: the folder moves as one, every
  page leaving a redirect. **Change the links** also rewrites the links to
  the moved pages on the other pages you may edit, each a new revision.
  The page's relative links (`./Page`) keep pointing where they did.
- **Delete** removes the page from the wiki; its history stays, and
  restoring a revision brings it back.

History is never rewritten, with two exceptions for admins, both recorded
with who did it and why (`lore audit`, or **Purges and anonymizations** on
the groups page): an old revision's text can be
**purged** (a pasted password, spam, something the law requires removed),
and a removed user's name can be **anonymized**. See
[Running lore](operations.md#purging-and-anonymizing).

## Drafts and review

Not every change should be published at once. In the edit form:

- **Save draft** keeps your text as a proposal only you can see. Opening the
  page's edit form again opens your draft. You have at most one proposal per
  page.
- **Ask for review** shares the proposal with the reviewers of the page,
  who may proofread it (change the text) and publish it. **Withdraw** makes
  it your draft again.
- **Proposals**, in the header, lists yours and those waiting for your
  review; the page tells its reviewers when one waits.

A proposal remembers the revision it started from. If the page changed
since, the proposal shows both texts, and publishing it is refused until you
look at them and choose **Rebase**, which keeps your text and takes the
current revision as its new start. An outdated proposal never overwrites
someone else's work.

The revision a proposal becomes names its author, and its comment names the
reviewer and anyone else who changed the text ("reviewed by bob; changes by
carol"). A proposed new page does not exist for readers until it is
published.

Where review is required for a part of the wiki (see
[Users and permissions](users.md)), the edit form offers only the draft and
review buttons, and a reviewer publishes every change.
