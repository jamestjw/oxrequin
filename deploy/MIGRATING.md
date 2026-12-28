# Migrate a systemd bot to the golichess image

Follow this guide if you installed the Lichess bot with `deploy/install.sh`.
The files of that installation are in `/opt/oxrequin`.

OxRequin images after 0.1.29 contain only the engine. The Lichess bot,
[golichess](https://github.com/jamestjw/golichess), has its own image. You
replace one Compose file so that golichess runs from its own image and uses the
engine from the OxRequin image. Your token, `config.yml`, matchmaking history,
and systemd units stay as they are.

**Migrate before the update timer pulls a newer image.** After that update, the
old Compose file starts the engine without the bot. The engine exits without an
error, and systemd restarts it every 10 seconds. If your bot is already in this
state, the same steps fix it.

## Before you start

Check that you can pull the golichess image:

```sh
sudo docker pull ghcr.io/jamestjw/golichess:0.1.0
```

If the pull fails, [stay on 0.1.29](#stay-on-0129) until the image is available.

## Replace the Compose file

1. Stop the bot and the update timer. The bot leaves any game that is running.

   ```sh
   sudo systemctl stop oxrequin-update.timer oxrequin
   ```

2. Back up the Compose file.

   ```sh
   cd /opt/oxrequin/deploy
   sudo cp compose.yaml compose.yaml.bak
   ```

3. Replace the contents of `/opt/oxrequin/deploy/compose.yaml` with this file:

   ```yaml
   services:
     engine:
       image: ghcr.io/jamestjw/oxrequin:latest
       pull_policy: always
       command: ["cp", "-a", "/app/.", "/engine/"]
       volumes:
         - engine:/engine

     golichess:
       image: ghcr.io/jamestjw/golichess:0.1.0
       depends_on:
         engine:
           condition: service_completed_successfully
       env_file:
         - .env
       environment:
         OXREQUIN_EVAL_FILE: /app/networks/oxrequin.nnue
         OXREQUIN_SYZYGY_PATH: /app/syzygy
       volumes:
         - engine:/app:ro
         - ./config:/config:ro
         - ../data:/data

   volumes:
     engine:
   ```

   The `engine` service copies the engine, network, tablebases, and books to a
   volume, and then it exits. golichess sees them under `/app`, so the paths in
   your `config.yml` still work.

4. If you changed the old `compose.yaml` or added variables other than
   `LICHESS_BOT_TOKEN` to `.env`, apply those changes to the `golichess` service.
   For example, to keep six-piece tables, mount their directory at `/extra` and
   set `OXREQUIN_SYZYGY_PATH` to `/app/syzygy:/extra`. Values under
   `environment` override values in `.env`.

5. Start the bot and the update timer.

   ```sh
   sudo systemctl start oxrequin oxrequin-update.timer
   ```

## Check the bot

1. Look for `connected to event stream` in the log.

   ```sh
   sudo journalctl -u oxrequin -f
   ```

2. Check that the engine finds its network and tablebases.

   ```sh
   cd /opt/oxrequin/deploy
   printf 'uci\nposition fen 7k/P7/8/8/8/8/8/4K3 w - - 0 1\ngo depth 1\nquit\n' |
   	sudo docker compose exec -T golichess /app/engines/requin
   ```

   Look for `id name requin NNUE` and for `tbhits` followed by a positive number.

`docker compose ps -a` shows the `engine` service as `Exited (0)`. That status
is normal.

## Update the bot after the migration

- **Engine.** The timer still checks for a new OxRequin image every 15 minutes
  and restarts the bot when it finds one.
- **golichess.** Change the image tag in `compose.yaml`, then run
  `sudo systemctl restart oxrequin`.

The `!version` answer no longer shows the OxRequin release. To show your own
text, add `release: "OxRequin"` to `config.yml`.

This repository no longer has the installation scripts. Keep
`/opt/oxrequin/deploy`, because the systemd units use its files.

## Stay on 0.1.29

To postpone the migration, keep the last image that contains the bot.

1. Stop the automatic updates.

   ```sh
   sudo systemctl disable --now oxrequin-update.timer
   ```

2. In `/opt/oxrequin/deploy/compose.yaml`, change the image to
   `ghcr.io/jamestjw/oxrequin:0.1.29`.

3. Restart the bot.

   ```sh
   sudo systemctl restart oxrequin
   ```

If you migrate later, turn the updates on again with
`sudo systemctl enable --now oxrequin-update.timer`.

To undo a migration, restore `compose.yaml.bak` as `compose.yaml`, and then
follow the steps in this section. The backup uses the `latest` image, which may
no longer contain the bot.

## Remove the bot

If you don't need the bot on this host, run:

```sh
sh /opt/oxrequin/deploy/uninstall.sh
```

The script removes the systemd units. It keeps your token, config, and history
in `/opt/oxrequin`.
