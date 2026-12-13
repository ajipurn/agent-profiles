# Localization

Agent Profiles supports English and Hebrew. Choose **Settings → General →
Language**, then quit and reopen the app. **System** follows the first supported
language in the macOS preferred-language list; English is the fallback.

Hebrew uses a right-to-left layout in Settings, the menu bar panel and copied
usage cards. Account names and provider names are not translated. Commands,
paths, provider IDs, saved settings and machine-readable CLI output retain their
original values.

## Adding or updating translations

`Sources/AgentLocalization/Resources/{en,he}.lproj/Localizable.strings` holds the
shared catalog. Call `L10n.tr("English source text")` for a visible string, or
`L10n.tr("Switched to %@", name)` for a sentence with runtime values. Translate
the whole sentence; positional placeholders such as `%2$@` allow reordering.
Never pass an interpolated Swift string as a lookup key.

Do not localize identifiers used by application logic. For example, usage
windows keep canonical titles internally, while their display title is
localized. Do not apply translation to a user-supplied account name.

`AgentLocalization` uses Foundation, so user-facing core errors can share the
same translations on every supported platform. The language is resolved once
per process so cached models, native menus and dialogs agree. System errors,
server-supplied messages and third-party framework dialogs may use their own
localization.

Run `make test` and `python3 -m unittest discover -s scripts/tests -v`. `make test`
pins the existing English regression fixtures with the process-only
`AGENT_PROFILES_LANGUAGE=en` override. For a direct `swift test` invocation, set
that environment variable too; no user preferences need to be changed. The Python
checks compare catalog coverage and formatting arguments; Swift tests exercise
language resolution, lookup and fallback. `scripts/package-app.sh` includes the
resource bundle and localized permission text before signing the app.

For an explicitly Hebrew preview, the packaged app may set `APDefaultLanguage`
to `he` in its Info.plist. An existing user language preference takes precedence.
This key is absent from normal builds.
