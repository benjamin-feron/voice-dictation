# 1. Text output: clipboard rather than typing into the active window

- Status: accepted
- Date: 2026-12-19

## Context

Once the speech is transcribed, the text has to reach the application the user is writing in. Two ways are possible: put it in the clipboard and let the user paste it with Ctrl+V, or type it directly into the active window.

On Wayland, an application cannot send keystrokes to the window of another one: this isolation is a deliberate security property. Typing into the active window therefore means simulating a keyboard, which needs a way around that isolation.

The project aims at running without extra privileges: no root daemon, no extra group, no change to the system configuration.

## Options

### A. Clipboard (current)

The text is copied with `wl-copy`; the user pastes it.

- No privilege and no system change.
- One extra key press (Ctrl+V) per dictation.
- Any application of the session can read the clipboard, as for any copied text.
- A clipboard manager such as Klipper keeps the dictated text in its history, possibly on disk. This is avoided by also offering the `x-kde-passwordManagerHint` MIME type with the value `secret`, which Klipper honours by leaving the entry out of its history. `wl-copy` offers a single MIME type per copy, so the project has its own small copy tool, `clipboard-copy` (see the update below).

### B. Virtual keyboard through `/dev/uinput` (`ydotool`, `dotool`)

A tool creates a virtual input device in the kernel and types the text with it.

- The user needs write access to `/dev/uinput`: a udev rule, installed as root.
- From then on, any program running under the user's account can type anything into any window, silently and for the whole session: for example commands into a terminal where `sudo` was just used.
- Granting that access through the `input` group, as some tools do, is worse: the group also gives read access to every input device, so any program of the user could log all keystrokes, passwords included.
- A dedicated rule giving write access to `/dev/uinput` only avoids the keylogging, not the keystroke injection.

This lowers the security of the system for the sake of one key press: rejected.

### C. Remote desktop portal (`org.freedesktop.portal.RemoteDesktop`)

The script asks the desktop, through xdg-desktop-portal, for a remote desktop session limited to the keyboard, then sends the text as key events (`NotifyKeyboardKeysym`). This is the mechanism used by remote control software on Wayland.

- No privilege and no system change: the desktop (xdg-desktop-portal-kde on Plasma) asks the user for consent, for this application only, and the permission can be refused or revoked.
- More complex to implement: a D-Bus dialogue with the portal, probably in a small Python script, instead of one `wl-copy` call.
- To be checked before any work: whether Plasma can remember the consent across sessions (restore token) or asks again at each session, and how characters outside the keyboard layout, such as French accented letters, are typed.

## Decision

Keep the clipboard (option A). If typing into the active window becomes worth the effort, use the remote desktop portal (option C), never a virtual keyboard through `/dev/uinput` (option B).

## Consequences

- The project still needs no privilege and changes nothing in the system.
- Each dictation ends with Ctrl+V.
- Dictations are kept out of Klipper's history (see option A and the update below).

## Update (2026-12-19)

`src/clipboard-copy.c` replaces `wl-copy`. It uses the wlr data-control protocol, as `wl-copy` does, and offers the text in the usual text MIME types plus `x-kde-passwordManagerHint` = `secret`. Like `wl-copy`, it stays in the background to serve the text and exits as soon as something else is copied: no service runs permanently. It needs `libwayland-dev` to build and nothing more to run.
