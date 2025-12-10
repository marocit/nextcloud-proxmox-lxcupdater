# ☁️ Nextcloud ZFS Update-Skript (LXC/Proxmox)

Dieses Bash-Skript automatisiert den sicheren Aktualisierungsprozess einer Nextcloud-Instanz, die in einem Proxmox LXC Container auf einem ZFS-Dateisystem läuft. Es nutzt ZFS-Snapshots als sofortigen Rückfallmechanismus und das Nextcloud Command Line Interface (`occ`) für ein sauberes Upgrade.

### 📝 Inhaltsverzeichnis

1.  [Voraussetzungen](#1-voraussetzungen)
2.  [Installation und Einrichtung](#2-installation-und-einrichtung)
3.  [Skript-Konfiguration](#3-skript-konfiguration)
4.  [Funktionsweise des Skripts](#4-funktionsweise-des-skripts)
5.  [Optionale n8n Webhook-Integration](#5-optionale-n8n-webhook-integration)

---

## 1. Voraussetzungen

* **Betriebssystem:** Proxmox VE Host mit ZFS Storage Pool.
* **Container:** Nextcloud muss in einem LXC Container auf dem Host laufen.
* **ZFS Dataset:** Der LXC muss ein eigenes ZFS-Dataset besitzen, das gesnapshotet werden kann (typischerweise das Root-Volume des Containers).
* **Tools:** `lxc-attach` und `zfs` müssen auf dem Host verfügbar sein.
* **Benutzer:** Das Skript muss als Benutzer ausgeführt werden, der **Root-Rechte** besitzt (z.B. per `cron` als Root oder über `sudo`).

---

## 2. Installation und Einrichtung

1.  **Skript herunterladen:**
    Speichern Sie den Code unter einem geeigneten Namen auf Ihrem Proxmox-Host, z.B. `/root/nextcloud_update.sh`.

2.  **Ausführbarmachen:**
    Stellen Sie sicher, dass das Skript ausführbar ist:
    ```bash
    chmod +x /root/nextcloud_update.sh
    ```

3.  **Konfiguration:**
    Passen Sie die Variablen im Abschnitt `--- KONFIGURATION FÜR PROXMOX/LXC ---` an Ihre Umgebung an (siehe Abschnitt 3).

4.  **Automatisierung (Cronjob):**
    Richten Sie einen Cronjob ein, um das Skript regelmäßig auszuführen (z.B. jede Nacht um 03:00 Uhr). Beachten Sie, dass das Skript nur dann ein Update durchführt, wenn Nextcloud selbst eine neue Version anbietet.

    Öffnen Sie die Root-Crontab:
    ```bash
    crontab -e
    ```
    Fügen Sie die folgende Zeile hinzu:
    ```cron
    0 3 * * * /root/nextcloud_update.sh > /var/log/nc_update.log 2>&1
    ```

---

## 3. Skript-Konfiguration

Passen Sie die folgenden Variablen im Skript an Ihre Umgebung an:

| Variable | Beispielwert | Beschreibung |
| :--- | :--- | :--- |
| `LXC_ID` | `"120"` | Die numerische ID Ihres Nextcloud LXC Containers. |
| `ZFS_DATASET_NAME` | `"tank/vmdata/subvol-120-disk-200"` | Der vollständige ZFS-Pfad zum Dataset des Containers. |
| `MAX_SNAPSHOTS` | `5` | Die maximale Anzahl von Snapshots, die behalten werden sollen. |
| `HTTP_USER` | `"www-data"` | Der Webserver-Benutzer im LXC (standardmäßig `www-data` bei Debian/Ubuntu). |
| `NEXTCLOUD_LXC_DIR`| `"/var/www/nextcloud"` | Der absolute Pfad zur Nextcloud-Installation **innerhalb** des Containers. |
| `N8N_WEBHOOK_ENABLED`| `"false"` | Auf `"true"` setzen, um die Benachrichtigung per Webhook zu aktivieren. |
| `N8N_WEBHOOK_URL` | `Ihre-URL` | URL Ihres n8n-Workflows (nur relevant bei aktiviertem Webhook). |

---

## 4. Funktionsweise des Skripts

Das Skript folgt einem sicheren, schrittweisen Masterplan zur Aktualisierung. 

| Schritt | Befehl/Aktion | Zweck |
| :--- | :--- | :--- |
| **1. Backup-Punkt** | `zfs snapshot` | **Kritisch:** Erstellt einen sofortigen, atomaren Snapshot des gesamten Containers. Bei einem Fehler kann sofort per `zfs rollback` wiederhergestellt werden. |
| **2. Vorbereitung** | `occ maintenance:mode --on` | Aktiviert den Wartungsmodus, um Benutzer während des Updates auszusperren. |
| **3. Update** | `updater.phar -n` | Führt den Download und die Aktualisierung der Nextcloud-Codebasis durch. |
| **4. Nachbereitung** | `occ upgrade` | Führt Datenbank-Migrationen und Konfigurations-Updates durch. |
| **5. Optimierung** | `occ db:add-missing-indices` | Optimiert die Datenbank nach dem Upgrade. |
| **6. Apps** | `occ app:update --all` | Aktualisiert alle installierten Nextcloud-Apps auf ihre neueste kompatible Version. |
| **7. Berechtigungen** | `chown -R` | Stellt sicher, dass die Dateiberechtigungen für den Webserver-Benutzer korrekt gesetzt sind. |
| **8. Abschluss** | `occ maintenance:mode --off` | Deaktiviert den Wartungsmodus und gibt die Instanz frei. |
| **9. Bereinigung** | `zfs destroy` | Führt eine Rotation durch und löscht die ältesten Snapshots, um Speicherplatz freizugeben (maximal 5 werden behalten). |
| **10. Optional** | `send_n8n_webhook` | Sendet den finalen Status (`SUCCESS` oder `FAILURE`) an einen konfigurierten Webhook. |

---

## 5. Optionale n8n Webhook-Integration

Wenn `N8N_WEBHOOK_ENABLED="true"` gesetzt ist, sendet das Skript nach Abschluss (oder bei einem kritischen Fehler) einen JSON-Payload an die konfigurierte URL.

### Gesendeter JSON Payload

Der Webhook wird mit dem folgenden Datenformat gesendet, was eine einfache Statusprüfung im n8n-Workflow ermöglicht:

```json
{
  "status": "SUCCESS" oder "FAILURE",
  "lxc_id": "120",
  "zfs_dataset": "tank/vmdata/subvol-120-disk-200",
  "snapshot_name": "tank/vmdata/subvol-120-disk-200@Nextcloud_update_20251210_1142",
  "timestamp": "2025-12-10 12:46:27",
  "message": "Nextcloud Update-Skript abgeschlossen. Status: SUCCESS"
}
