# Move the systemd bot to golichess

OxRequin images after 0.1.29 don't contain the Lichess bot. The systemd service
now comes from [golichess](https://github.com/jamestjw/golichess). It checks for
new golichess and OxRequin images every 15 minutes.

The old service can exit without an error when it pulls an engine-only image.
If you already use golichess, skip the migration.

## Replace the old service

Run the installers as your regular user on a Linux host with Docker Compose,
systemd, and `sudo`. Keep the old configuration until you verify the new service.

1. Remove the old service. The script keeps your files in `/opt/oxrequin`.

   ```sh
   sh /opt/oxrequin/deploy/uninstall.sh
   ```

2. Get golichess and create its config files.

   ```sh
   git clone https://github.com/jamestjw/golichess.git
   cd golichess
   sh deploy/install.sh
   ```

3. Copy the value of `LICHESS_BOT_TOKEN` in `/opt/oxrequin/deploy/.env` to
   `OXREQUIN_TOKEN` in `/opt/golichess/.env`.

4. Transfer custom settings from `/opt/oxrequin/deploy/config/config.yml` to
   `/opt/golichess/config/config.yml`. Keep the new paths under `/engines/oxrequin`.
   To use Test80, set these options under the OxRequin account's `engine.uci_options`.
   Docker Compose copies the files without the engine image's environment variables.

   ```yaml
   EvalFile: /engines/oxrequin/networks/oxrequin.nnue
   SyzygyPath: /engines/oxrequin/syzygy
   ```

5. If you have matchmaking history, copy it.

   ```sh
   sudo cp -i /opt/oxrequin/data/matchmaking.json /opt/golichess/data/oxrequin.json
   ```

6. Start the service, and check that the log shows `connected to event stream`.

   ```sh
   sh deploy/install.sh
   sudo journalctl -u golichess -f
   ```

## Configure opening books

The engine does not read opening books. golichess reads them through its
`engine.polyglot.books` setting and uses the first book with a matching move.
List `book-overrides.bin` before `perfect2023/Perfect2023.bin`.

`book-overrides.bin` plays `5...O-O` after
`1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.O-O Nf6 5.Re1` to avoid the knight shuffle.
