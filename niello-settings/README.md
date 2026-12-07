# Niello Settings

Change Niello-specific settings from Noctalia. v1 manages the
authentication method — Duo Push vs password — for sudo and polkit.
The plugin is a thin front end over the `niello-settings` CLI: the
service entry runs the CLI, and the panel shows what it reports. The
plugin itself never edits anything.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/niello-settings` |
| Entries | Panel: `control`; service: `engine` |

## Requirements

Install `niello-settings` on `PATH` (on Niello it ships via Homebrew:
`brew install akinus21/tap/niello-settings`; niello-init ensures it).
Without it the panel only reports the CLI as missing. Applying a
change also requires a working polkit agent, because the CLI
self-elevates through `pkexec`.

## Usage

Open the panel:

```sh
noctalia msg panel-toggle akinus/niello-settings:control
```

The panel shows the **live system state** — the ground truth from
`niello-settings auth status` and `niello-settings auth provisioned`
— which is not the same thing as the declared preference in Settings
(see below). Its **Use Duo Push** / **Use Password** buttons apply a
method immediately through the engine service. The panel also reports
the awkward states honestly:

- `not-installed` — the managed pam_duo line is absent from the PAM
  files (Duo was never wired on this system), so there is nothing to
  switch.
- `mixed` — sudo, sudo-i and polkit-1 disagree; applying either
  method rewrites all three consistently.
- Duo selected but **not provisioned** — only the placeholder Duo
  config is present, so pushes cannot be sent and authentication
  falls back to the password until real keys are provisioned in
  `/etc/duo/pam_duo.conf`.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `auth_method` | `select` | `duo` | The declared preference, edited in Settings → Plugins → Niello Settings. `duo` = Duo Push primary with password fallback; `password` = the stock password stack only. When it changes, the engine service applies it through the CLI. The service baselines the current value at startup and only follows changes, so editing the setting while the shell is stopped takes effect at the next change, not at startup. |

## Notes

- **Elevation:** applying a change edits `/etc/pam.d/sudo`,
  `/etc/pam.d/sudo-i` and `/etc/pam.d/polkit-1`, which needs root.
  The CLI self-elevates through `pkexec`, so applying a change —
  from the Settings dropdown or from the panel — raises a polkit
  prompt. The plugin and the service always run unprivileged.
- **Files changed:** the CLI comments/uncomments one managed line
  (`auth sufficient pam_duo.so conf=/etc/duo/pam_duo.conf`, marker
  `# niello-settings: `) in the three PAM files, all-or-nothing, and
  verifies the result. Nothing else is touched.
- The CLI works standalone too: `niello-settings auth status |
  provisioned | duo | password`.
