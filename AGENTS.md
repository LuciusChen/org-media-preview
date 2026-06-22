# AGENTS.md

Project instructions for AI-assisted work on `org-media-preview`.

This file is self-contained. It adapts the relevant Emacs Lisp, MELPA, testing,
and change-discipline rules from `~/repos/coding-guidelines`.

## Project Shape

- This is a small Emacs Lisp package. Keep it compact unless a split creates a
  stable responsibility boundary.
- The main package file is `org-media-preview.el`. Package metadata belongs
  there unless the project is deliberately split.
- Loading the file must not alter the user's active editing behavior. Activation
  must stay explicit through commands or `org-media-preview-mode`.
- The package's core promise is temporary preview: do not save remote image or
  video media files as part of previewing.
- Preview rendering is ephemeral. Clear previews before saving, and avoid
  leaving generated files such as media, thumbnails, or `.elc` files in the
  project tree.
- Target public URLs that do not require login, cookies, DRM, or browser-only
  verification. Do not add login/session scraping behavior.

## Change Discipline

- Find the root cause before changing behavior. Name the failing layer before
  patching.
- After two failed fixes on the same issue, stop patching and switch to
  diagnosis only until the failure mode is understood.
- Fix the layer that owns the problem instead of compensating with timing hacks,
  broad fallbacks, duplicate parsing, or UI-only workarounds.
- Prefer boring, direct code over clever dispatch layers or speculative
  abstractions.
- Add helpers only when they simplify multiple call sites, centralize a real
  rule, or clarify ownership.
- Do not split files for cosmetic reasons. Split only around durable workflows,
  external boundaries, or lifecycle/state ownership.
- Remove dead code entirely. Do not leave compatibility shims, commented-out
  approaches, or "removed" comments unless a public compatibility contract
  requires them.
- User-visible changes must update `README.org` in the same change. This
  includes defaults, commands, key behavior, preview behavior, and dependency
  expectations.

## Emacs Lisp Rules

- Public symbols use the `org-media-preview-` prefix. Internal symbols use
  `org-media-preview--`.
- Predicate names end in `-p`.
- Prefix intentionally unused arguments with `_`.
- Use `if-let*` and `when-let*` for conditional binding, and `pcase-let` for
  structured destructuring.
- Prefer stock Emacs primitives and protocols over custom frameworks.
- Interactive commands must stay thin: validate context, call internal
  functions, and surface user-facing feedback.
- Use `user-error` for user-caused problems. Use `error` for programmer bugs.
- Use `condition-case` only at explicit I/O, process, network, image-decoding,
  or command boundaries. Internal logic should fail clearly.
- Do not call another package's private `--` symbols. If Org or another
  dependency does not expose a public API, implement the needed behavior locally
  or depend on a public API.
- Require runtime dependencies explicitly. Do not rely on transitive loading.
- Avoid `with-eval-after-load` in package code unless registering an optional
  integration at a clear package boundary.

## State And Rendering

- Use `defcustom` for user configuration with precise `:type` and `:group`.
- Use `defvar-local` for per-buffer state and plain `defvar` for global/shared
  state.
- Use text properties for data-bearing annotations and overlays for ephemeral
  visuals.
- Put action data such as URLs in text properties or overlay properties rather
  than parsing displayed strings.
- Rendering should be deterministic from structured state and cached metadata,
  not from visible strings.
- Preview replacement must not unexpectedly move point or window position.
- Async process and URL callbacks must clean up timers, process buffers, and
  overlays they own.

## Autoloads

- Add `;;;###autoload` only to user-facing commands and user-facing minor modes.
- Do not autoload internal helpers, variables, or private modes.
- Public `defun`, `defmacro`, `defcustom`, and `defvar` forms need docstrings.
- Docstring first lines must be complete sentences ending with a period.
- Argument names in docstrings should be uppercased where they are referenced.

## MELPA / Package Rules

- Main file first line format:
  `;;; org-media-preview.el --- Short description -*- lexical-binding: t; -*-`
- The first-line description must not include "for Emacs" or repeat the package
  name, and should stay under 60 characters.
- Required main-file headers:
  `Author`, `URL`, `Version`, and `Package-Requires`.
- `Package-Requires` must list all direct dependencies with minimum versions,
  including the declared Emacs baseline.
- Do not silently raise the Emacs or Org baseline. If a newer API is required,
  update package metadata and README together.
- Before using a newer Emacs API, verify when it was introduced. Guard or avoid
  symbols above the declared baseline.
- Keep package metadata in the main package file. If the package is split later,
  implementation files should not duplicate `Package-Requires`.
- Split implementation files still need formal license metadata, preferably
  `SPDX-License-Identifier`.
- If MELPA checklist attribution such as `Assisted-by` becomes required, keep it
  in the main package file.
- Last line of each distributable `.el` file must be:
  `;;; file.el ends here`.

## Tests

- Bug fixes need a regression test that fails for the old behavior when
  practical. If an existing test already proves the path, update that test.
- Test the real dispatch path for dispatcher bugs involving hooks, commands,
  async callbacks, process sentinels, link preview handlers, or Org integration.
- Helper-level tests are fine, but they must not be the only coverage for a
  public workflow regression.
- Tests must assert outcomes that distinguish the intended behavior from a
  hard-coded implementation.
- Match test weight to risk. Keep narrow changes narrow, and broaden coverage
  for shared behavior or user-visible workflows.
- Do not weaken tests to satisfy implementation. Fix the implementation or
  explicitly change the behavior and docs.

## Quality Gates

- Byte-compile distributable Emacs Lisp files with zero warnings.
- Run the full ERT suite under `test/`.
- Run `checkdoc` on distributable Emacs Lisp files and fix actionable warnings.
- Run `package-lint` when available. For this MELPA-style package, the main file
  is `org-media-preview.el`.
- Before a commit, read the full diff and remove dead code, duplicate logic,
  debug leftovers, generated files, and accidental `.elc` files.
- Scan for forbidden dependency internals when touching Org integration or
  other package boundaries.

## Standard Commands

```sh
emacs --batch -L . --eval '(progn (require (quote bytecomp)) (let ((byte-compile-dest-file-function (lambda (_file) "/private/tmp/org-media-preview.elc"))) (byte-compile-file "org-media-preview.el")))'
emacs --batch -L . -L test -l test/org-media-preview-test.el -f ert-run-tests-batch-and-exit
emacs --batch -L . --eval '(progn (require (quote checkdoc)) (find-file "org-media-preview.el") (checkdoc-current-buffer t))'
emacs --batch -L . --eval '(progn (require (quote package-lint)) (package-lint-batch-and-exit "org-media-preview.el"))'
find . -name '*.elc' -print
```

Run `package-lint` only when it is installed in the active Emacs environment.
