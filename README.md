# Multi stats for KOReader

Share a summary of your KOReader reading statistics with a friend, and see theirs on your own Kindle. Both of you sync through one private Dropbox app folder. Nothing else is involved: no server, no account system.

What your friend sees, on two pages:

1. **At a glance** (reading time today and this week, compared with last week, and your current streak), **Last 7 days** (a bar chart, plus your daily average over 30 days) and **Currently reading** (up to 3 books opened in the last 14 days, with progress bars)
2. **All time** (total reading time and number of books started) and **More books** (your other books, most recent first, as many as fit on the page)

## How it works

- The plugin **only reads** KOReader's `statistics.sqlite3`. It opens the file read-only, and never changes it or any other plugin's settings.
- It builds a small JSON summary (no page-by-page timestamps, no raw database) and uploads it to the Dropbox app folder as `<your-name>.json`.
- It downloads every other `*.json` in that folder and shows each one as a friend.
- Its own settings live in `koreader/settings/multistats.lua`, and its cache in `koreader/settings/multistats/`.

## Install

Do this on both Kindles.

1. Download `multistats.koplugin-vX.Y.Z.zip` from the [latest release](../../releases/latest) and unzip it. You get a folder called `multistats.koplugin`.
2. Connect the Kindle over USB and copy that folder into `koreader/plugins/`. You end up with `koreader/plugins/multistats.koplugin/main.lua`.
3. Copy `multistats-setup.txt` (see below) into the `koreader/` folder itself, next to `plugins/`.
4. Eject the Kindle and restart KOReader.
5. You'll see "Multi stats: Dropbox is set up". The setup file is then deleted from the device, since it holds secrets.
6. Open the **Tools** menu (wrench icon; Multi stats is near the end, often on page 2), choose **Multi stats → Your name** and enter a name.
7. Choose **Sync now**.

To update, replace the `multistats.koplugin` folder with the new one. Your settings stay.

To uninstall, delete `koreader/plugins/multistats.koplugin`, plus `koreader/settings/multistats.lua` and `koreader/settings/multistats/` if you want to remove its data too.

## Dropbox setup (once, on a computer)

One person does this, then gives the same `multistats-setup.txt` to both Kindles.

1. Go to <https://www.dropbox.com/developers/apps> and click **Create app**.
2. Choose **Scoped access**, then **App folder**, and give it a unique name (e.g. `multistats-yourname`).
3. On the **Permissions** tab, tick `files.metadata.read`, `files.content.read` and `files.content.write`, then click **Submit**.
4. On the **Settings** tab, copy the **App key** and **App secret**.
5. Open this URL in a browser, with your key in place of `APP_KEY`. Click **Allow** and copy the code Dropbox shows you:

   ```
   https://www.dropbox.com/oauth2/authorize?client_id=APP_KEY&token_access_type=offline&response_type=code
   ```

6. Swap the code for a refresh token right away, since the code expires quickly:

   ```sh
   curl https://api.dropbox.com/oauth2/token \
     -d code=THE_CODE -d grant_type=authorization_code -u APP_KEY:APP_SECRET
   ```

   Copy `refresh_token` from the answer.
7. Create `multistats-setup.txt`:

   ```
   app_key=YOUR_APP_KEY
   app_secret=YOUR_APP_SECRET
   refresh_token=YOUR_REFRESH_TOKEN
   ```

These values only reach that one app folder (`Apps/<app name>/` in your Dropbox). To cut access off, delete the app or revoke its token on the Dropbox developer page.

You can also enter the three values by hand under **Multi stats → Dropbox → Enter values by hand**.

## Using it

- **Multi stats → View friends' stats** opens the screen. Swipe left or right to change pages, and swipe down (or tap ✕) to close. The menu icon at top left switches between friends, shows your own shared stats, or syncs.
- **Sync now** publishes your summary and fetches your friends'. It asks to turn on Wi-Fi if it's off.
- **Automatic sync** (on by default) runs quietly a few seconds after you close a book, and when Wi-Fi connects, at most every 15 minutes. It never turns Wi-Fi on and never shows popups. If Wi-Fi is off, it just waits for the next chance.
- **"Someone already shares stats as …":** another device already uses that name. If it was you on an earlier install, choose **That's me**. Otherwise pick another name.
- **"Dropbox needs reconnecting":** the token was revoked. Copy a fresh `multistats-setup.txt` to the device and restart KOReader.

How the numbers are calculated:

- **Progress** is the furthest page read in KOReader's statistics, so it's an estimate.
- **Days and weeks** use the reader's own time zone, and weeks start on Monday.
- **Streak** counts consecutive days with at least one minute of reading, ending today or yesterday.

## Development

```sh
sudo apt-get install lua5.1 lua-busted lua-check lua-dkjson zip
make check   # luacheck + busted
make zip     # dist/multistats.koplugin-v<version>.zip
```

Pure logic (`dates`, `summary`, `view`, `text`, `dropbox`, `sync`) has no KOReader dependencies and is unit-tested under `spec/`. `statsdb`, `ui/insights` and `main.lua` need KOReader. To test them in the desktop emulator:

1. Symlink the plugin into the emulator's `plugins/` folder.
2. Build a fake stats database with `tools/make_fixture_db.py`.
3. Drive it with `tools/emulator-patch.lua`, installed as a user patch. Set `MS_ACTION` to `mine`, `friends`, `sync` or `menu`, and `MS_SHOT` to the screenshot path prefix.

## License

AGPL-3.0, the same license as KOReader. See [LICENSE](LICENSE).
