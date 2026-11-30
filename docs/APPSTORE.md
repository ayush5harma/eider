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

## The bot

`@eeveedecrypterbot` ("Eevee IPA Decrypter") has no public documentation; this
is its own welcome text and what it did on 1 Dec 2026:

- It takes an App Store link sent as a plain message, with or without the
  app's name in the path, and answers with a document named
  `<bundle id>-<version>-eeveedecrypter.ipa`. No `/start` is needed once the
  chat exists.
- An app it already has is answered within a second. Its welcome text says a
  free account gets 3 apps a day that are not already cached, that cached
  apps do not count, and that paid apps, apps over 4 GB, TestFlight builds
  and older versions need its subscription. It also says that using several
  accounts or "other suspicious activity" gets accounts banned, and offers a
  paid HTTP API for automation. Eider sends one message per Get or Update you
  ask for and nothing on its own.
- An app it cannot get is answered at once with "The application for this
  identifier is unavailable in the supported regions or does not exist."
  Eider ends the request on those words.

## What is measured and what is not

Measured on macOS 27.3 with tdl 0.20.4, signed in to a real Telegram account,
against the real bot on 1 Dec 2026:

- `eider appstore get com.tinyspeck.chatlyio`: sent
  `https://apps.apple.com/in/app/id618783545` through `tdl forward --edit`,
  got Slack 26.11.30 (192 MB) in 53 seconds, byte for byte the file the bot
  gives in the Telegram app.
- `eider appstore get app.ish.iSH --install`: iSH 1.3.2 installed in 12
  seconds with the listing recorded as its origin; `eider open` found it
  running. With the library's record set back to 1.3.0, `eider list` showed
  `-> 1.3.2` and `eider update --all` asked the bot again and installed it.
- A listing the bot refuses (`--country SE`, id 1434660322) stopped after 4
  seconds with the bot's words and `appstore.request`.
- Signed out, `eider appstore get` stops with
  `appstore.telegram_signed_out` before sending anything.
- tdl's download and checksum, and the `HOME` isolation (`~/.tdl` was never
  created).

Measured against stand-ins only:

- The sign-in sheet's conversation with `tdl login -T code`. In 0.1.16 the
  sheet asked for the code a second time and then failed: survey prints an
  answered prompt again with its answer ("? Enter Code: 12345"), and that was
  read as a new request. Fixed in 0.1.17 and checked against a stand-in built
  on survey 2.3.7 itself (`Scripts/probes/survey-tdl`), not yet against
  Telegram. `eider appstore telegram login` in a terminal signs in to the
  same store and was used for the measurements above.
- The Mac app's own flow from Get to the install sheet and the Updates page
  (`AppStoreModelTests`; the pages are drawn by `--snapshot`). It uses the
  same `DecryptBot` and `TelegramTool` as the command line.

Not measured:

- An app the bot does not have cached: how long it takes and what it says
  while it works. Both measured apps were cached.
- How the bot words reaching the daily limit. Eider ends a request on an
  answer containing "limit", which is a guess.
- Whether the bot always serves the store's current version. If it delivers
  an older one than the listing, the update offer stays after installing.
