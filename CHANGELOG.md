# Changelog

Key user-visible changes to XFinder. Newest first.

## [0.8.6] - Resumable App Updates

### Improved
- Resume interrupted app updates after cancellation or relaunch by checking for updates again. Only matching packages reuse saved progress.
- Automatically retry transient network failures and switch between GitHub Releases and the GitHub API. Sparkle still verifies the signed archive before installation.
- Keep update progress separate from media downloads, saved queues and download history. These improvements apply to updates started from this version onward.

## [0.8.5] - Media CLI and Shared Download Queues

### Added
- Use the bundled `xfinder media` CLI for headless downloads with named jobs, resumable queues, verified history, stream checks, JSON status and optional JSONL progress.
- Add links to the running app from Terminal or Codex. Pause, resume, skip, cancel or retry failures from either interface without replacing the existing queue.
- Link the launcher in XFinder.app/Contents/Resources to your PATH once. It follows future app updates without a source checkout.

## [0.8.4] - Resumable Download Queues and Diagnostics

### Added
- Inspect the latest 200 download attempts, including failure stage and HTTP status when available. Retry transient network failures twice using retained files and warn before disk space runs out.
- Restore the last download queue after relaunch, keep resumable partial files, pause after the current item, and reuse verified local downloads.
- Paste multiple media URLs and download them in order. Duplicate URLs and YouTube timestamps for the same video are merged. Retry individual items or all unfinished downloads without repeating successful ones.
- Pause and resume transfers, skip the current item, and see queue outcomes separately from current-stream size, speed and ETA. Configure parallel fragments for supported streams.

## [0.8.3] - Save Media to External Drives

### Fixed
- Save completed downloads directly to exFAT drives without overwriting existing files.
- Keep the completed file if saving fails. Reveal it in Finder or retry saving to another folder without downloading again.
- Distinguish write permissions, insufficient space, unsupported file systems and filename conflicts.

## [0.8.2] - Media Downloads and File Management

### Added
- Download media from a URL to a chosen folder with progress, cancellation and Reveal in Finder. Apple Silicon packages include yt-dlp, FFmpeg, ffprobe and Node.js.
- Detect the site from the link, download audio only or cap video quality at 480p, 720p, 1080p, 1440p or 2160p.

### Fixed
- Open a mounted external drive from Locations in the sidebar. The list updates when a volume mounts, unmounts, or is renamed.
- Paste files from the context menu in list, icon, and column views, including directly into a folder. Copies run in the background, preserve existing files with the same name, and support undo.
- Clicking outside a file or folder name ends inline editing in list, icon, and column views. A changed name is saved; Return still confirms and Escape cancels.

## [0.8.0] - Safe In-App Updates

### Added
- Sparkle update checks, optional automatic downloads, and signed update archives. Existing v0.7.1 users must manually install the first updater-enabled release once.
- Release tools for signed/notarized upgrade candidates, isolated HTTPS upgrade acceptance, and archive signature verification.

### Fixed
- Quit, window close, and update installation protect unsaved Markdown edits, save conflicts, and ongoing file operations. Saving must finish successfully before proceeding.
- Resuming an update dismisses Settings before requesting a restart, rechecks live safety, and preserves the retry action while an error dialog is still open.
- Quit confirmation uses an asynchronous window sheet so file-task completions and the interface remain responsive while waiting for a decision.

Release availability is determined by GitHub Releases; upgrade and performance acceptance are required before publication.

## [0.7.1] — File Creation and Column Browsing

### Added
- File panes have an always-visible New menu and contextual creation in list, icon, and column views. Name a Markdown document or folder before creating it, with an explicit destination and optional direct editing.

### Fixed
- Column browsing stays visible when a child is selected. Newly created items are revealed in the originating pane without collapsing expanded folders or overwriting existing files.

## [0.7.0] — Usage Insights and Performance

### Changed
- File pane directory size no longer rescans the whole tree on every folder change. The scan skips dependency, VCS, and build directories plus package contents, stops at a fixed budget, and shows an approximate total. Git status no longer writes `.git` locks that retrigger the folder watcher.

### Added
- Token Usage: local AI tool usage statistics, trends, quota information and optional estimated costs, with links to related sessions.
- Network Status: proxy subscription usage and VPN/tunnel traffic counters.
- Settings: app version, manual update checks and disk capacity information.
- File panes: item count and bounded background directory-size estimates.

## [0.6.2] — Toolbar Cleanup

### Changed
- Removes the top-right Activity & Errors button, error badge, and tooltip; Debug mode retains the restart shortcut.

## [0.6.1] — Signed Distribution and Settings

### Added
- Developer ID signed and Apple-notarized releases with offline verification tickets.

### Changed
- Settings removes the Claude integration section; About now opens a concise feature overview with the GitHub repository link.

## [0.6.0] — Network Status Center

### Added
- Network Status center in the sidebar with bounded checks for OpenAI API, Claude API, Baidu, Tencent, and custom HTTP(S) endpoints.
- Egress IP/approximate region and provider availability-risk indicators, with live API rejection kept separate from policy-list inference.
- On-demand stability monitoring with latency, P95, jitter, success rate, DNS/TCP/TLS/TTFB detail, and bounded history sparklines.
- Live physical-interface upload/download rates plus an explicit, cancellable macOS `networkQuality` capacity test.

## [0.5.0] — Agent Center and Session Review

### Added
- Agent Center unifies Inbox and Sessions navigation, adds rendered Markdown session reading/copying, and supports direct project/session round trips.
- File lists can now sort by Size and Kind as well as Name and Modified.

### Changed
- Agent Center shares a persistent session metadata catalog and samples oversized transcripts with hard performance limits.
- Markdown sessions group consecutive fragments into IM-style turns, with user input on the right and assistant replies on the left.

### Fixed
- File double-click handling is reliable across list, icon, and column views, including video-heavy folders; external-open failures now appear in Activity & Errors.
- Codex sessions use the same generated or renamed display titles shown by Codex instead of always using the first user message.

## [0.4.0] — Markdown Workflow and Finder Polish

### Added
- Built-in lightweight Markdown reading and editing with preview/source/split modes and protected saves.
- Markdown reader improvements: same-folder Markdown navigation, in-document search, task checkbox toggling, `==highlight==` rendering, rich-text copy, PDF export, syntax cheatsheet insertion, and note/meeting/research templates.
- Markdown external-change sync for clean documents, with activity feedback and changed-block highlighting.
- Read Aloud for documents and searchable PDFs, with optional Doubao Speech and automatic system-voice fallback.
- Skill Center search: a search box in the filter bar narrows the catalog by skill name or description, combined with the state/agent filters.
- Skill Center now also scans Codex skills (`~/.codex/skills/<name>/SKILL.md`) as a first-class "Codex" agent — Codex started storing skills in the same SKILL.md format, so they now appear in the unified catalog (and aggregate/flag drift against same-named Claude/Trae skills). Its `.system` internals and vendor imports are left out.
- Agent Inbox: local project-level review workbench for Claude / Codex activity, git changes, risk findings, related sessions, and commit-message drafts.
- Agent Inbox project governance: pin important projects, multi-select projects, bulk-hide low-value projects, and persist those preferences locally.
- Finder-style file essentials: Quick Look, Get Info, File Actions menu, recursive search, duplicate, undo/redo for common operations, and cancellable compression tasks.

### Changed
- File row context menus are grouped by open/view actions, copy actions, organization actions, and destructive actions; they now include a Finder-compatible Copy command alongside Copy Path and Copy To.
- Markdown window toolbar labels and feedback are clearer, including copy confirmation and a shorter PDF export label.
- Agent Inbox now reuses an in-memory snapshot when reopened; manual refresh performs the full rescan.
- Agent Inbox reads full transcripts only after a project is selected, keeping the project list fast.
- Related sessions in Agent Inbox can jump directly into the full session view; the sidebar keeps that view as `All Sessions`.
- Agent Inbox detail text is selectable for copying paths, findings, related-session text, decisions, todos, and commit drafts.
- What's New / CHANGELOG content is now summarized around major functional changes instead of exhaustive implementation notes.

### Fixed
- Selecting a file no longer quickly slips into rename mode; rename keeps Finder-like delayed behavior and context-menu access.
- Empty Markdown files open cleanly without parser/read errors.
- Folder ordering stays stable when filesystem refreshes happen in a project folder.
- Markdown Read Aloud can be stopped by clicking the read button again.
- Markdown windows no longer show overlapping duplicate title text.
- Cmd+A selects visible files in the focused pane.
- Compression failures now report clearer diagnostics and avoid leaving the UI waiting on a lost zip process.
- Reduced file-pane CPU spikes during large expanded lists and bursty filesystem changes.

## [0.3.0] — Agent-Aware File Management

### Highlights
- Renamed the app/package/release artifacts to XFinder.
- Added Skill Center and Session Center for local agent skills and transcripts.
- Added git-aware panes: row badges, project status, recent changes, in-app diff, and optional Claude explanation.
- Added Claude Code bridge actions while keeping Claude integration opt-in.
- Added hidden-file browsing, app-package browsing, stars, multi-pane layout improvements, live refresh, and bilingual UI.
- Added CI, swift-format, swift-testing coverage, architecture docs, and project collaboration rules.

## [0.1.5]

- Baseline tagged release: multi-pane browsing, rename, drag-move between panes, sorting, adaptive resizable columns, toolbar double-click zoom, and GitHub Release distribution.
