// Open-dialog bookkeeping for lib/utils/dialog.js, kept in its own module so
// surfaces that only need to ask "is a dialog up?" (lib/common_popup.js) do not
// have to import the dialog builder itself.

// Stack of open dialogs so keyboard handling only targets the topmost one.
export const stack = []

// True while an alert/confirm/prompt is up. The dialog is modal, so a pointer
// event during that time belongs to the dialog — surfaces that dismiss on an
// outside click use this to stay put instead of reading the dialog's own
// buttons as "outside".
export function isDialogOpen() {
  return stack.length > 0
}
