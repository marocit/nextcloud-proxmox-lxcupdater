#!/bin/bash

# --- KONFIGURATION FÜR PROXMOX/LXC ---
# Die ID des Nextcloud LXC Containers
LXC_ID="120"

# Der Name des ZFS-Storage Pools (ANGESPASST: tank/vmdata/subvol-120-disk-200)
ZFS_DATASET_NAME="tank/vmdata/subvol-${LXC_ID}-disk-200"

# Maximal zu behaltende Snapshots
MAX_SNAPSHOTS=5

# Der Benutzer im LXC, unter dem der Webserver läuft (oft www-data)
HTTP_USER="www-data"

# Pfad zur Nextcloud-Installation IM LXC Container
NEXTCLOUD_LXC_DIR="/var/www/nextcloud"

# Snapshot-Name (wird mit Zeitstempel ergänzt)
SNAPSHOT_PREFIX="@Nextcloud_update_"
SNAPSHOT_NAME="${SNAPSHOT_PREFIX}$(date +%Y%m%d_%H%M)"

# --- KONFIGURATION FÜR n8n WEBHOOK (Optional) ---
# Schalter: auf 'true' setzen, um den Webhook zu aktivieren. Auf 'false' (oder jede andere) lassen, um ihn zu deaktivieren.
N8N_WEBHOOK_ENABLED="false" 

# Die URL des n8n Webhooks (MUSS angepasst werden, falls N8N_WEBHOOK_ENABLED=true)
N8N_WEBHOOK_URL="https://n8n.ihredomain.de/webhook/IhreWebhookID/IhreSchluessel"

# Status (Standardmäßig auf FAILURE, wird bei Erfolg am Ende auf SUCCESS gesetzt)
UPDATE_STATUS="FAILURE"
TIMESTAMP=$(date +%Y-%m-%d\ %H:%M:%S)

# --- FUNKTIONEN ---

# Funktion zur Ausführung von Befehlen INNERHALB des LXC
run_lxc_command() {
    lxc-attach "$LXC_ID" -- bash -c "$@"
}

# Funktion zur Ausführung von Nextcloud-CLI-Befehlen (im LXC als www-data)
run_nc_command() {
    run_lxc_command "sudo -u $HTTP_USER php $NEXTCLOUD_LXC_DIR/occ $@"
}

# Funktion zur Ausführung des Nextcloud Updater-Tools (im LXC als www-data)
run_updater_command() {
    run_lxc_command "sudo -u $HTTP_USER php $NEXTCLOUD_LXC_DIR/updater/updater.phar -n"
}

# Funktion zum Senden des n8n Webhooks (NUR wenn aktiviert)
send_n8n_webhook() {
    if [ "$N8N_WEBHOOK_ENABLED" != "true" ]; then
        echo "n8n Webhook ist deaktiviert. Überspringe Versand."
        return 0
    fi

    echo "Sende Status ($UPDATE_STATUS) an n8n Webhook..."

    # Payload im JSON-Format
    PAYLOAD=$(cat <<EOF
{
  "status": "$UPDATE_STATUS",
  "lxc_id": "$LXC_ID",
  "zfs_dataset": "$ZFS_DATASET_NAME",
  "snapshot_name": "${ZFS_DATASET_NAME}${SNAPSHOT_NAME}",
  "timestamp": "$TIMESTAMP",
  "message": "Nextcloud Update-Skript abgeschlossen. Status: $UPDATE_STATUS"
}
EOF
)
    # Senden des POST-Requests mit curl
    if curl -s -o /dev/null -w "%{http_code}" -X POST -H "Content-Type: application/json" -d "$PAYLOAD" "$N8N_WEBHOOK_URL" | grep -q "20[0-9]"; then
        echo "n8n Webhook erfolgreich gesendet."
    else
        echo "FEHLER: Konnte n8n Webhook nicht senden. Prüfen Sie die URL und die Netzwerkverbindung."
    fi
}


# Funktion zur Bereinigung alter Snapshots
cleanup_snapshots() {
    echo "--------------------------------------------------------"
    echo "Starte ZFS Snapshot Rotation (Maximal $MAX_SNAPSHOTS behalten)..."

    SNAPSHOT_LIST=$(zfs list -H -o name -t snapshot -s creation "$ZFS_DATASET_NAME" | grep "$ZFS_DATASET_NAME$SNAPSHOT_PREFIX")

    SNAPSHOT_COUNT=$(echo "$SNAPSHOT_LIST" | wc -l)

    if [ "$SNAPSHOT_COUNT" -gt "$MAX_SNAPSHOTS" ]; then
        SNAP_TO_DELETE=$((SNAPSHOT_COUNT - MAX_SNAPSHOTS))
        echo "Es wurden $SNAPSHOT_COUNT Snapshots gefunden. Die ältesten $SNAP_TO_DELETE Snapshots werden gelöscht."

        SNAPSHOTS_TO_DESTROY=$(echo "$SNAPSHOT_LIST" | head -n "$SNAP_TO_DELETE")

        echo "$SNAPSHOTS_TO_DESTROY" | while read SNAPSHOT; do
            echo "    Lösche alten Snapshot: $SNAPSHOT"
            zfs destroy "$SNAPSHOT"
        done

        echo "Snapshot-Rotation abgeschlossen."
    else
        echo "Es sind nur $SNAPSHOT_COUNT Snapshots vorhanden. Keine Bereinigung notwendig (Limit: $MAX_SNAPSHOTS)."
    fi
    echo "--------------------------------------------------------"
}

# --- HAUPTABLAUF ---

echo "--- Nextcloud Update-Skript gestartet am $(date) ---"

# 1. ZFS Snapshot erstellen
echo "1. Erstelle ZFS Snapshot $SNAPSHOT_NAME..."
if ! zfs snapshot "${ZFS_DATASET_NAME}${SNAPSHOT_NAME}"; then
    echo "SCHWERWIEGENDER FEHLER: Konnte ZFS Snapshot nicht erstellen. Update abgebrochen."
    send_n8n_webhook
    exit 1
fi
echo "ZFS Snapshot erfolgreich erstellt."


# 2. Wartungsmodus aktivieren (im LXC)
echo "2. Aktiviere Wartungsmodus im LXC $LXC_ID..."
if ! run_nc_command maintenance:mode --on; then
    echo "FEHLER: Konnte Wartungsmodus nicht aktivieren. Bitte manuell prüfen."
fi
echo "Wartungsmodus ist AN."

# 3. Nextcloud Update und Upgrade durchführen
echo "3. Starte Nextcloud Updater und Upgrade..."
# Updater
if ! run_updater_command; then
    echo "FEHLER: Der Nextcloud Updater ist fehlgeschlagen."
    run_nc_command maintenance:mode --off
    send_n8n_webhook
    exit 1
fi

# OCC Upgrade
if ! run_nc_command upgrade; then
    echo "FEHLER: Das OCC Upgrade ist fehlgeschlagen. Bitte prüfen Sie die Protokolle."
    run_nc_command maintenance:mode --off
    send_n8n_webhook
    exit 1
fi

# Datenbankoptimierung und -bereinigung
run_nc_command db:add-missing-indices
run_nc_command db:add-missing-columns
run_nc_command db:convert-filecache-bigint

# KORRIGIERTER BEFEHL: App-Updates durchführen
echo "Starte App-Updates..."
if ! run_lxc_command "sudo -u $HTTP_USER php $NEXTCLOUD_LXC_DIR/occ app:update --all"; then
    echo "WARNUNG: Konnte Nextcloud Apps nicht aktualisieren. Das Haupt-Upgrade war aber erfolgreich."
fi

echo "Nextcloud Upgrade und Optimierungen abgeschlossen."

# 4. Dateiberechtigungen korrigieren (optional, im LXC)
echo "4. Korrigiere Dateiberechtigungen (optional)..."
run_lxc_command "chown -R $HTTP_USER:$HTTP_USER $NEXTCLOUD_LXC_DIR/"

# 5. Wartungsmodus deaktivieren (im LXC)
echo "5. Deaktiviere Wartungsmodus..."
if ! run_nc_command maintenance:mode --off; then
    echo "WARNUNG: Konnte Wartungsmodus nicht deaktivieren. Muss manuell erfolgen."
fi
echo "Wartungsmodus ist AUS."

# 6. Snapshot-Bereinigung durchführen
cleanup_snapshots

# 7. Erfolgsstatus setzen und Webhook senden
UPDATE_STATUS="SUCCESS"
send_n8n_webhook

echo "--- Nextcloud Update-Skript erfolgreich abgeschlossen! ---"

exit 0