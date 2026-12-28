# Move the systemd bot to golichess

OxRequin images after 0.1.29 don't contain the Lichess bot. The systemd service
now comes from [golichess](https://github.com/jamestjw/golichess). It checks for
new golichess and OxRequin images every 15 minutes.

Without the move, the old service pulls the next OxRequin image, and the bot
stops without an error.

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

4. If you changed settings in `/opt/oxrequin/deploy/config/config.yml`, make the
   same changes in `/opt/golichess/config/config.yml`. Keep the new file paths.

5. If you have matchmaking history, copy it.

   ```sh
   sudo cp /opt/oxrequin/data/matchmaking.json /opt/golichess/data/oxrequin.json
   ```

6. Start the service, and check that the log shows `connected to event stream`.

   ```sh
   sh deploy/install.sh
   sudo journalctl -u golichess -f
   ```

7. Delete `/opt/oxrequin` when you no longer need it.
