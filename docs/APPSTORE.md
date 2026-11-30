# The App Store section

Mac app and CLI only. The section searches Apple's public App Store listings
and, for an app the store lists as free, asks a third-party Telegram bot
(`@eeveedecrypterbot`) for a decrypted IPA from your own Telegram account.
The file the bot sends back goes through the same install path as an IPA from
a source or from disk.

Eider itself decrypts nothing and holds no Apple account. The bot is not part
of Eider, not run by Eider's author and can change or stop at any time. What
it sends is as untrusted as any other IPA, and a binary that is still
encrypted is refused like everywhere else. Whether you may obtain an app this
way depends on its licence, Apple's terms and your local law; weighing that
is yours to do.

## What it does, step by step

1. **Search.** `https://itunes.apple.com/search` and `/lookup` (no account,
   no key), for the country of this Mac's region or `--country`. Only
   `kind == "software"` results are kept.
2. **Get.** Refused before anything is sent unless the listing's price is 0.
   Eider sends the listing's address,
   `https://apps.apple.com/<country>/app/id<id>`, to the bot, then reads the
   chat every 4 seconds for up to 30 minutes. The newest thing the bot said is
   shown under the button while it waits.
3. **Download.** The first message after the request that carries a document
   named `*.ipa` is the delivery (one whose name contains the bundle id wins
   when there are several). It is saved under
   `~/Library/Application Support/Eider/Telegram/` under the bot's own file
   name.
4. **Install.** In the app the usual install sheet opens. On the command line
   `eider appstore get` only saves the file unless you pass `--install`.

Requests run one at a time; later ones wait in a queue.

## Telegram: tdl

Eider has no Telegram client of its own. It runs
[tdl](https://github.com/iyear/tdl) 0.20.4 as a separate program (AGPL-3.0,
unmodified, not bundled and not linked). "Install tdl" in the section, or
`eider appstore telegram setup`, downloads the pinned release archive from
tdl's GitHub releases, checks its SHA-256 and unpacks the one binary into
`Eider/Telegram/bin/tdl`. A `tdl` already in `/opt/homebrew/bin`,
`/usr/local/bin`, `~/go/bin` or a Nix profile is used instead.

- **Sign-in happens once.** The sheet asks for your phone number, then the
  login code Telegram sends, then the two-step password if the account has
  one. Eider passes each answer to `tdl login -T code` on a pseudo-terminal
  and keeps none of them; tdl keeps the session. tdl signs in with Telegram
  Desktop's application id, so the session is listed as a desktop client
  under Settings > Devices in Telegram.
- **Its files stay in Eider's folder.** tdl is run with `HOME` set to
  `Eider/Telegram`, so its store and logs are under `Eider/Telegram/.tdl` and
  a `~/.tdl` of your own is neither read nor written (measured: a plain
  `--storage` flag still writes logs to `~/.tdl`).
- **Sign Out forgets the session on this Mac** by deleting that store. It
  does not end the session on Telegram's side; do that under Devices.
- **Sending text.** tdl has no "send a message" command. Eider uses
  `tdl forward --edit '"<text>"'` on an old text-only post of the
  public `@telegram` channel, which tdl re-sends as a new message with the
  text replaced. Nothing of that post reaches the bot.
- **Every result is checked by effect.** tdl exits 0 when a send or a
  download fails, so a send counts only when the message is in the chat on
  re-reading, and a download only when the file is on disk.
- **One tdl at a time.** Its store takes a lock with a 1 second timeout, so
  all calls go through one queue.

## Updates

An app installed from the section records the listing's address as its
origin. Check for Updates, and the check at launch when the saved answers are
older than six hours, reads Apple's current listing for each such app; a
newer version appears on the Updates page with "App Store" as its source.
Update asks the bot for the new version and installs it over the app with
the options it was installed with. Update All runs them one after another.
An app that came from the App Store section is offered its App Store update
even when a source lists the same bundle id.

`eider list` and `eider update` do the same on the command line: `list`
reads Apple's current listing for each App Store app (one request per app,
none when no such app is installed) and marks a newer version, and
`update <bundle-id>` or `update --all` asks the bot and installs over the
app. `eider appstore get <id> --install` on an installed app also updates it
in place.

## Command line

```
eider appstore search slack --limit 5
eider appstore info com.tinyspeck.chatlyio        # or an App Store id, or an apps.apple.com address
eider appstore telegram setup                      # download tdl
eider appstore telegram login                      # tdl asks for the number, code and password
eider appstore telegram status
eider appstore get com.tinyspeck.chatlyio          # save the IPA
eider appstore get com.tinyspeck.chatlyio --install
eider appstore telegram logout
```

All take `--json`; `search`, `info` and `get` take `--country`. Failures
carry stable codes: `appstore.not_found`, `appstore.search`,
`appstore.tdl_missing`, `appstore.telegram_signed_out`, `appstore.telegram`
and `appstore.request` (the app is not free, the bot refused, or nothing
came in time).

## What is measured and what is not

Measured on macOS 27.3 with tdl 0.20.4:

- Search, lookup and the listing address against Apple's live service.
- The tdl download, its checksum and the `HOME` isolation.
- Signed-out detection: `eider appstore get` stops with
  `appstore.telegram_signed_out` before sending anything.
- The sign-in conversation, the send, the chat reading, the download and the
  queue against a stand-in for tdl (`TelegramToolTests`) and a stand-in
  bridge (`AppStoreModelTests`, `DecryptBotTests`).
- The whole command-line path against a stand-in for tdl that answers every
  request with the open-source iSH 1.3.2 IPA, and Apple's live listing:
  `appstore get app.ish.iSH --install` installed it and recorded
  `https://apps.apple.com/in/app/id1436902243` as its origin; with the
  library's record set back to 1.3.0, `eider list` showed `-> 1.3.2` and
  `eider update --all` fetched and installed it; `eider open` found it
  running.
- The section's pages and the sign-in sheet, drawn by `--snapshot`.

Not measured yet, because no Telegram account was signed in while this was
built:

- The sign-in against Telegram itself.
- The `forward --edit` send against Telegram itself (read from tdl's source
  only).
- Everything about the bot. It publishes no documentation, so these are
  assumptions: that it accepts a bare listing address, that it answers with a
  document named `*.ipa` rather than a link or a button, that it needs no
  `/start` first, and that it serves the store's current version. If the bot
  delivers an older version than the listing, the update offer stays after
  installing.
- The words the bot uses to refuse. `DecryptBot.refusals` is empty, so a
  refusal is shown as the bot's words and the request ends only when the 30
  minutes are up or you cancel it.
