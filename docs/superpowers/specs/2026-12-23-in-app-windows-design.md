# In-app windows

Intent: keep an invoice open while opening a voucher or a statement beside it, to
match figures. Approved by the user on 2026-12-23.

## Approaches
- **In-app floating windows (chosen).** One engine, one database connection, full
  entry. Cannot leave the main window for a second screen.
- Extra OS windows with write access: each engine opens the database itself;
  risk of locked saves and stale figures. Rejected.
- A third-party window package: the existing dialogs need their own navigator
  each; the layer is small enough to own.

## Design
- `WindowLayer` sits above the app's navigator. Each window has its own
  navigator, so the existing dialogs, their questions and pickers work unchanged.
- Invoices, vouchers, batch voucher, equipment forms, statement and reports open
  as windows. Without the layer they open as ordinary dialogs.
- Drag, resize, maximize, minimize to a bottom bar. A saved document cannot be
  opened in two windows.
- Unsaved input is asked about on closing, signing out and leaving the program.
- A modal dialog of the main screens opened later covers the windows until it
  closes.
