# Installation complète du jukebox sur Raspberry Pi 2 B

Guide mis à jour le 17 décembre 2026 : intégration WLED livrée par Fable, couleurs de l'écran et vitesse suivant le tempo.

Cette révision est alignée sur la documentation `docs/physical-controls.md` transmise par Fable. Elle décrit la livraison, sans prétendre que l'intégration a été testée sur le Pi. Elle ajoute ta récupération Wi-Fi en Phase 1 bis et les réglages anti-veille automatique en Phase 9 §2 bis. Les tests automatiques sur Mac, le test manuel `xrandr` réussi et les validations matérielles encore nécessaires sont distingués en Phase 14. Si les nouveaux fichiers ne sont pas dans ta copie du dépôt, transfère d'abord la livraison Fable ; ne recrée pas l'ancien script Power à la main.

La nouvelle **Phase 13 bis** suit la documentation d'implémentation Fable « LED strip following the screen (WLED) », transmise dans `Texte collé(3).txt`, plutôt que les intentions de l'ancienne spécification. Le contrôleur LED reste alimenté en **5 V permanent** ; le MOSFET existant coupe seulement le **ruban 24 V**. L'application transmet les couleurs et les modes, puis adapte la vitesse au tempo de l'analyseur natif. Elle ne synchronise pas chaque éclair sur un battement et ne règle pas la luminosité du ruban.

**Installation déjà fonctionnelle : ne repars pas de zéro.** Utilise `JUKEBOX_MISE_A_JOUR_WLED_FR.md`, la procédure dédiée à cette livraison, puis les validations de la Phase 13 bis. Elle conserve `/home/jukebox/src/jukebox-app`, `/opt/jukebox`, `/etc/jukebox/jukebox.env`, les binaires audio natifs, les réglages USB/Shairport, les boutons et le kiosk. Pas de réinstallation de l'OS, de migration de base de données, de nouveau câblage ni de mise à jour du firmware WLED pour cette étape.

Ce guide part de zéro. Il suppose que tu disposes maintenant de :

- un Raspberry Pi 2 Model B avec 1 Go de RAM ;
- une carte microSD de 16 Go qui peut contenir une ancienne installation ;
- un écran Acer V173 non tactile à entrée VGA, relié au HDMI du Pi par l'adaptateur existant ;
- une application Phoenix/LiveView terminée sur ton ordinateur ;
- un iPhone qui enverra la musique par AirPlay ;
- un amplificateur TPA3116D2 et des haut-parleurs passifs ;
- des boutons physiques, un Xin-Mo et des éclairages basse tension ;
- pour la Phase 13 bis, le contrôleur WLED existant accessible sur le même réseau local que le Pi.

La cible est volontairement légère :

- Raspberry Pi OS Lite 32 bits ;
- aucune interface de bureau complète ;
- Shairport Sync relié explicitement au DAC USB ALSA, puis au périphérique de copie `jukebox_tap` pour les animations audio-réactives ;
- Mosquitto pour les métadonnées et les commandes ;
- Phoenix sous forme de release de production ARMv7 ;
- X11, Openbox et un seul Chromium en mode kiosk ;
- services `systemd` pour tout relancer automatiquement.

```mermaid
flowchart TD
    I["iPhone / YouTube Music"] -->|"AirPlay classique"| S["Shairport Sync"]
    S -->|"Audio"| A["ALSA jukebox_tap → DAC → amplificateur"]
    A -->|"Copie PCM"| R["Analyseur audio natif"]
    R -->|"Niveaux et rythme"| P
    S -->|"Métadonnées MQTT"| M["Mosquitto"]
    M --> P["Phoenix / LiveView"]
    P --> C["Chromium kiosk → écran"]
    C -->|"Palette de la pochette"| P
    P -->|"Couleurs, mode et vitesse via HTTP local"| L["Contrôleur WLED → ruban"]
    B["8 boutons → Xin-Mo USB"] --> P
    W["Bouton Power → GPIO3"] --> X["Veille / arrêt / réveil"]
```

Le Pi 2 est assez puissant pour l'audio et Phoenix. Chromium sera le composant limitant. Nous éviterons donc Docker, le bureau complet, les effets graphiques lourds et les services inutiles.

> Important : ne commence pas encore les branchements GPIO, Xin-Mo ou MOSFET. On valide d'abord le système, le réseau, le son, AirPlay et l'application.

---

# Phase 0 — Préparer le matériel

## Matériel nécessaire pour l'installation

- Raspberry Pi 2 Model B ;
- alimentation micro-USB stable de 5 V / 2 à 2,5 A ;
- carte microSD de 16 Go ;
- lecteur de microSD pour le Mac ;
- écran et câble HDMI ;
- câble Ethernet relié à la box ;
- clavier USB uniquement pour le dépannage ;
- câble jack 3,5 mm ou DAC USB pour le son ;
- un autre ordinateur connecté au même réseau.

Le Pi 2 ne possède pas de Wi-Fi intégré. Le câble Ethernet est donc la solution recommandée. Une clé Wi-Fi USB compatible Linux pourra être ajoutée plus tard si le câble est impossible.

## Sauvegarder l'ancienne carte si nécessaire

Raspberry Pi Imager va effacer entièrement la carte. Si elle contient quelque chose d'important, crée d'abord une image de sauvegarde ou utilise une autre carte.

Une carte de 16 Go suffit pour ce montage minimal, mais une carte ancienne peut être lente ou usée. Pour la version définitive, une microSD neuve de 32 Go, A1/A2 ou High Endurance, restera préférable.

---

# Phase 1 — Installer Raspberry Pi OS Lite 32 bits

## 1. Installer Raspberry Pi Imager sur le Mac

Télécharge Raspberry Pi Imager depuis :

https://www.raspberrypi.com/software/

Installe puis ouvre l'application.

## 2. Écrire le bon système sur la microSD

Dans Raspberry Pi Imager :

1. `Choose Device` : sélectionne `Raspberry Pi 2` ou `Raspberry Pi 2 Model B`.
2. `Choose OS` : ouvre `Raspberry Pi OS (other)`.
3. Sélectionne **Raspberry Pi OS Lite (32-bit)**.
4. Vérifie qu'il s'agit bien de la version 32 bits sans environnement graphique.
5. Ne sélectionne ni 64 bits, ni Desktop, ni Full.
6. `Choose Storage` : sélectionne uniquement la carte de 16 Go.

À la date de ce guide, la version courante est basée sur Debian 13 `trixie`, compatible avec tous les Raspberry Pi et occupant environ 2,6 Go après installation. Elle fournit aussi une version récente d'Elixir, ce qui simplifie le déploiement de l'application Phoenix.

Dans les réglages avancés d'Imager, utilise :

| Réglage | Valeur |
| --- | --- |
| Hostname | `jukebox` |
| Username | `jukebox` |
| Password | un mot de passe provisoire solide |
| Timezone | `Europe/Paris` |
| Keyboard | `fr` |
| SSH | activé, mot de passe autorisé pour le premier démarrage |

Tu peux laisser les champs Wi-Fi vides si tu utilises Ethernet. Si tu possèdes déjà une clé Wi-Fi USB compatible, tu peux saisir le SSID, le mot de passe et le pays `FR`, mais garde l'Ethernet branché pour la première installation.

Lance `Write`, confirme l'effacement puis attends la fin de la vérification.

## 3. Premier démarrage

Raspberry totalement débranché :

1. insère la carte microSD ;
2. branche l'écran HDMI ;
3. branche le câble Ethernet ;
4. branche temporairement un clavier si tu le souhaites ;
5. ne branche encore aucun bouton ou MOSFET sur les GPIO ;
6. branche l'alimentation micro-USB en dernier.

Attends trois à cinq minutes pour le premier démarrage.

## 4. Se connecter en SSH depuis le Mac

Dans Terminal :

```bash
ssh jukebox@jukebox.local
```

Réponds `yes`, puis saisis le mot de passe créé dans Imager.

Si le nom local ne répond pas, récupère l'adresse IP dans l'interface de ta box, puis utilise par exemple :

```bash
ssh jukebox@192.168.1.42
```

## 5. Vérifier que la bonne architecture est installée

```bash
cat /proc/device-tree/model
echo
uname -m
dpkg --print-architecture
cat /etc/os-release
free -h
df -h /
```

Résultats attendus :

- le modèle contient `Raspberry Pi 2 Model B` ;
- `uname -m` affiche normalement `armv7l` ;
- l'architecture Debian est `armhf` ;
- le système est 32 bits ;
- la mémoire totale est proche de 1 Go ;
- plusieurs gigaoctets restent libres.

Même si certaines révisions du Pi 2 possèdent un processeur capable de 64 bits, nous conservons volontairement l'OS 32 bits pour assurer la compatibilité avec toutes les révisions.

## 6. Mettre le système à jour

```bash
sudo apt update
sudo apt -y full-upgrade
sudo apt clean
sudo reboot
```

Attends deux à trois minutes, puis reconnecte-toi en SSH.

## 7. Installer les outils de base

```bash
sudo apt install -y --no-install-recommends \
  git curl ca-certificates rsync nano htop file openssl \
  build-essential pkg-config \
  alsa-utils avahi-daemon avahi-utils \
  mosquitto mosquitto-clients
```

Active Avahi, qui permet à l'iPhone de découvrir le jukebox sur le réseau :

```bash
sudo systemctl enable --now avahi-daemon
systemctl is-active avahi-daemon
```

La dernière commande doit répondre `active`.

## 8. Limiter les journaux sur la carte de 16 Go

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
sudo nano /etc/systemd/journald.conf.d/jukebox.conf
```

Ajoute :

```ini
[Journal]
SystemMaxUse=100M
RuntimeMaxUse=50M
MaxRetentionSec=7day
```

Puis applique :

```bash
sudo systemctl restart systemd-journald
sudo journalctl --vacuum-size=100M
df -h /
```

---

# Phase 1 bis — Stabiliser le Wi-Fi et récupérer une panne au démarrage

Cette phase concerne ta clé Wi-Fi `wlan0` et ton profil **`netplan-wlan0-HENON-box`**. Elle reprend le mécanisme que tu as déjà installé ; si les fichiers existent, vérifie-les avant de les remplacer et garde leurs copies. Elle ne s'applique pas à une installation Ethernet seule.

Le service de récupération réseau est distinct du watchdog du contrôleur Power. Il vérifie la présence d'une **adresse IPv4 globale**, pas l'accès à Internet, le DNS, la qualité radio ni la santé du pilote USB. Une adresse IPv4 conservée malgré une liaison bloquée peut donc lui faire manquer une panne.

## 1. Réglages NetworkManager

Vérifie d'abord les noms, sans afficher les secrets du réseau :

```bash
systemctl is-active NetworkManager
nmcli -f NAME,UUID,TYPE,DEVICE connection show
ip -br addr show wlan0
```

Puis applique les réglages sur le profil existant, sans en créer un deuxième :

```bash
sudo nmcli connection modify "netplan-wlan0-HENON-box" \
  connection.autoconnect yes \
  connection.autoconnect-retries 0 \
  802-11-wireless.powersave 2

nmcli -f connection.autoconnect,connection.autoconnect-retries,802-11-wireless.powersave \
  connection show "netplan-wlan0-HENON-box"
```

Valeurs attendues : autoconnect `yes`, retries `0` (sans limite de tentatives d'activation) et powersave `2` (économie d'énergie Wi-Fi désactivée). Elles ne réparent pas à elles seules une clé ou un pilote figés.

Les réglages du profil sont utilisés lors des activations de connexion ; ne force pas une coupure du Wi-Fi depuis ta seule session SSH. Ce profil provenant de Netplan, **relis ces trois valeurs après le prochain redémarrage**. Si elles reviennent aux anciennes valeurs, il faut corriger leur configuration source Netplan ; ne multiplie pas les profils ni les scripts de modification. Ne lance pas un `netplan apply` à l'aveugle sur la seule connexion disponible.

**Incident constaté en décembre :** les photos montraient un profil Wi-Fi absent et un ancien YAML Netplan vide. La recréation du profil a ensuite réussi : `wlan0` connecté, IPv4 attribuée, nouveau YAML non vide. Cela ne permet pas de connaître la cause de la disparition initiale. Un répertoire `/etc/NetworkManager/system-connections` vide n'est pas à lui seul une anomalie lorsque l'intégration Netplan stocke les profils dans `/etc/netplan`. Vérifie la reconnexion et les trois réglages après un redémarrage normal. Ne publie pas les YAML : ils peuvent contenir le mot de passe Wi-Fi. Les deux points d'accès `HENON-box` sont compatibles avec la présence du répéteur ; ce n'est pas une preuve de panne. Cette mise à jour WLED ne nécessite aucune nouvelle modification du Wi-Fi du Pi ni du watchdog.

## 2. Comportement et limites de la récupération

- Premier contrôle prévu quatre minutes après le démarrage.
- Ensuite, contrôle environ deux minutes après la fin du précédent, avec une marge de planification de 30 secondes ; une reconnexion peut ajouter jusqu'à une minute.
- IPv4 présente sur `wlan0` : aucune reconnexion, compteur et garde remis à zéro.
- IPv4 absente : tentative sur le profil nommé ; après trois tentatives consécutives infructueuses, demande d'un redémarrage Linux propre.
- Un fichier persistant empêche un deuxième redémarrage tant qu'aucun contrôle n'a constaté le retour d'une IPv4.

**Ce n'est pas « un redémarrage maximum par jour ».** Une IPv4 retrouvée réarme la protection ; des pannes intermittentes peuvent donc provoquer de nouveaux redémarrages. Une box éteinte, un mauvais profil ou une configuration volontairement IPv6 seule peuvent aussi déclencher cette logique. Elle n'identifie pas forcément une clé bloquée. Elle ne tient pas compte d'un Ethernet fonctionnel : désactive-la si tu passes en Ethernet seul.

**La surveillance continue en veille logicielle.** Son redémarrage interrompt musique, kiosk et SSH, puis le contrôleur Power repart avec ses états initiaux : le jukebox peut sortir de sa veille et rallumer ses charges. Il ne mémorise pas ici l'état de veille entre deux boots. Désactive le timer pour une utilisation hors réseau ou une maintenance où ce comportement n'est pas souhaité. Le bouton Power en arrêt complet (`HALT`) n'est pas réveillé par ce timer.

## 3. Installer ou comparer le script

Pour modifier une installation existante, arrête d'abord le timer, puis l'éventuel service en cours ; ces deux commandes ne sont nécessaires que si les unités existent :

```bash
sudo systemctl disable --now jukebox-wifi-recover.timer
sudo systemctl stop jukebox-wifi-recover.service
```

Arrêter le timer seul n'arrête pas une vérification déjà lancée. Un redémarrage déjà demandé peut être en cours : ne considère pas ces commandes comme une garantie d'annulation.

Sauvegarde les fichiers existants avant modification. Ne supprime pas le fichier de garde anti-redémarrage pour « nettoyer » une mise à jour.

```bash
sudo nano /usr/local/sbin/jukebox-wifi-recover
```

La version ci-dessous conserve ton mécanisme et ses chemins, avec trois protections explicites : sortie de `nmcli` en anglais, attente limitée si NetworkManager ne répond pas, et refus de redémarrer si la garde persistante ne peut pas être écrite. Ces ajustements ne sont pas appliqués automatiquement au Pi par la mise à jour de ce document.

```bash
#!/bin/bash
export LC_ALL=C

IFACE="wlan0"
PROFILE="netplan-wlan0-HENON-box"
FAIL_FILE="/run/jukebox-wifi-failures"
GUARD_FILE="/var/lib/jukebox-wifi-recover/reboot-attempted"

if ! mkdir -p /var/lib/jukebox-wifi-recover; then
  logger -t jukebox-wifi "Répertoire de garde inaccessible : abandon"
  exit 1
fi

# Ne rien forcer si NetworkManager ne répond pas.
if ! WIFI_STATE=$(timeout 5s nmcli -g WIFI general); then
  logger -t jukebox-wifi "État NetworkManager indisponible : contrôle ignoré"
  exit 0
fi

# Respecter une désactivation volontaire du Wi-Fi.
if [ "$WIFI_STATE" != "enabled" ]; then
  exit 0
fi

has_ipv4() {
  ip -4 -o addr show dev "$IFACE" scope global 2>/dev/null |
    grep -q 'inet '
}

if has_ipv4; then
  rm -f "$FAIL_FILE" "$GUARD_FILE"
  exit 0
fi

logger -t jukebox-wifi "IPv4 Wi-Fi absente : tentative de reconnexion"
timeout 60s nmcli -w 50 connection up id "$PROFILE" \
  ifname "$IFACE" >/dev/null 2>&1

if has_ipv4; then
  logger -t jukebox-wifi "Connexion rétablie"
  rm -f "$FAIL_FILE" "$GUARD_FILE"
  exit 0
fi

FAILURES=$(cat "$FAIL_FILE" 2>/dev/null || echo 0)
case "$FAILURES" in
  ''|*[!0-9]*) FAILURES=0 ;;
esac
FAILURES=$((FAILURES + 1))
printf '%s\n' "$FAILURES" > "$FAIL_FILE"
logger -t jukebox-wifi "Échec de reconnexion : $FAILURES"

if [ "$FAILURES" -ge 3 ] && [ ! -f "$GUARD_FILE" ]; then
  if ! touch "$GUARD_FILE"; then
    logger -t jukebox-wifi "Garde persistante impossible : redémarrage refusé"
    exit 1
  fi
  logger -t jukebox-wifi "IPv4 Wi-Fi toujours absente : redémarrage du Pi"
  systemctl --no-block reboot
fi
```

Puis vérifie la syntaxe et les droits :

```bash
sudo chown root:root /usr/local/sbin/jukebox-wifi-recover
sudo chmod 755 /usr/local/sbin/jukebox-wifi-recover
sudo bash -n /usr/local/sbin/jukebox-wifi-recover
```

Le compteur est dans `/run` (RAM). La garde `/var/lib/jukebox-wifi-recover/reboot-attempted` survit au redémarrage sur la microSD. Elle n'est pas réécrite toutes les deux minutes ; elle est créée avant le reboot et supprimée après constat d'une IPv4. La protection suppose que la carte SD reste inscriptible et conserve ce fichier.

## 4. Service et timer systemd

Crée ou mets à jour :

```bash
sudo nano /etc/systemd/system/jukebox-wifi-recover.service
```

```ini
[Unit]
Description=Jukebox Wi-Fi automatic recovery
Wants=NetworkManager.service
After=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/jukebox-wifi-recover
```

Puis :

```bash
sudo nano /etc/systemd/system/jukebox-wifi-recover.timer
```

```ini
[Unit]
Description=Check Jukebox Wi-Fi periodically

[Timer]
OnBootSec=4min
OnUnitInactiveSec=2min
AccuracySec=30s
Unit=jukebox-wifi-recover.service

[Install]
WantedBy=timers.target
```

Active uniquement le timer ; il lance lui-même le service :

```bash
sudo chown root:root /etc/systemd/system/jukebox-wifi-recover.service \
  /etc/systemd/system/jukebox-wifi-recover.timer
sudo chmod 644 /etc/systemd/system/jukebox-wifi-recover.service \
  /etc/systemd/system/jukebox-wifi-recover.timer
sudo systemctl daemon-reload
sudo systemctl enable --now jukebox-wifi-recover.timer
systemctl list-timers --all | grep jukebox-wifi
```

Si le Pi est déjà démarré depuis plus de quatre minutes, activer le timer peut lancer un contrôle immédiatement : `OnBootSec` est relatif au boot, pas à la commande d'activation.

## 5. Vérifier sans provoquer de panne

Quand le Wi-Fi fonctionne **et qu'une IPv4 est bien présente**, teste :

```bash
ip -4 -o addr show dev wlan0 scope global
sudo systemctl start jukebox-wifi-recover.service
systemctl status jukebox-wifi-recover.service --no-pager
systemctl show jukebox-wifi-recover.service -p Result -p ExecMainStatus
journalctl -t jukebox-wifi -n 30 --no-pager
```

Un service `oneshot` terminé avec `Result=success` et `ExecMainStatus=0` est normalement `inactive (dead)`. Cela prouve seulement que cette exécution s'est terminée sans erreur, pas que toute panne future sera récupérée. Le chemin « IPv4 déjà présente » peut ne rien ajouter au journal.

Ne débranche pas la clé et ne coupe pas volontairement la box pour tester via ta seule session SSH. En cas de vraie panne, consulte aussi `journalctl -u NetworkManager -b` et les messages USB du noyau ; ce mécanisme est une récupération, pas un diagnostic de la cause.

Pour désactiver le mécanisme avant une maintenance, conserve ses fichiers et sa garde :

```bash
sudo systemctl disable --now jukebox-wifi-recover.timer
sudo systemctl stop jukebox-wifi-recover.service
```

Pour le réactiver ensuite :

```bash
sudo systemctl enable --now jukebox-wifi-recover.timer
```

---

# Phase 2 — Installer un environnement graphique minimal

Nous n'installons pas le bureau Raspberry Pi. Nous ajoutons uniquement ce dont Chromium a besoin.

```bash
sudo apt install -y --no-install-recommends \
  xserver-xorg x11-xserver-utils xinit openbox \
  chromium unclutter
```

Ajoute l'utilisateur aux groupes utiles :

```bash
sudo usermod -aG audio,video,input,render,gpio jukebox
```

Configure une connexion automatique sur la console :

```bash
sudo raspi-config
```

Dans les menus :

1. `System Options` ;
2. `Boot / Auto Login` ;
3. choisis **Console Autologin** ;
4. ne choisis pas Desktop Autologin ;
5. quitte avec `Finish` sans ajouter encore le lancement de Chromium.

Nous terminerons la configuration kiosk après avoir installé Phoenix.

---

# Phase 3 — Valider le son avant AirPlay

Ne continue pas tant que Linux ne produit pas un son correct.

## 1. Brancher le DAC USB

Cette installation utilise explicitement le DAC USB. Branche le DAC au Pi, puis sa sortie analogique à l'amplificateur. La sortie audio `default` du système ne sera pas utilisée, car elle peut pointer vers HDMI ou vers une autre carte.

Commence avec le volume de l'amplificateur très bas.

## 2. Lister les périphériques ALSA

```bash
aplay -l
aplay -L
```

Conserve cette sortie. Le nom exact du DAC servira éventuellement dans la configuration Shairport.

## 3. Identifier et tester explicitement le DAC USB

Dans cette installation, le périphérique attendu est :

```text
plughw:CARD=Audio,DEV=0
```

Vérifie qu'il existe :

```bash
aplay -L | grep -A2 -B1 'CARD=Audio'
```

Si le nom est différent, conserve le nom réellement affiché et remplace-le dans toutes les commandes suivantes.

```bash
speaker-test -D plughw:CARD=Audio,DEV=0 -c 2 -r 44100 -F S16_LE -t wav
```

Tu dois entendre alternativement `Front Left` et `Front Right`. Arrête avec `Ctrl+C`.

Si aucun son ne sort :

```bash
alsamixer
```

- `F6` : sélectionner la carte audio ;
- flèches : régler le volume ;
- `M` : retirer le mute ;
- `Esc` : quitter.

Ne continue pas tant que cette commande ne produit pas correctement les canaux gauche et droit. Le reste du guide utilise toujours ce périphérique précis, jamais `default`.

---

# Phase 4 — Configurer MQTT localement

Mosquitto doit être accessible uniquement depuis le Raspberry.

```bash
sudo nano /etc/mosquitto/conf.d/jukebox-local.conf
```

Ajoute :

```conf
listener 1883 127.0.0.1
allow_anonymous true
persistence false
```

Puis :

```bash
sudo systemctl enable --now mosquitto
sudo systemctl restart mosquitto
systemctl is-active mosquitto
```

Test rapide dans une première session SSH :

```bash
mosquitto_sub -h 127.0.0.1 -t jukebox/test
```

Dans une seconde session :

```bash
mosquitto_pub -h 127.0.0.1 -t jukebox/test -m bonjour
```

La première session doit afficher `bonjour`. Arrête-la avec `Ctrl+C`.

---

# Phase 5 — Installer Shairport Sync

Nous utilisons **AirPlay classique** dans la première version : il est suffisant pour un seul jukebox et permet le contrôle distant le plus mature dans Shairport Sync.

Sur Raspberry Pi OS Lite, il n'y a ni PipeWire ni PulseAudio. Shairport utilisera donc ALSA directement et fonctionnera comme service système.

## 1. Installer les dépendances

```bash
sudo apt install -y --no-install-recommends \
  autoconf automake libtool \
  libpopt-dev libconfig-dev libasound2-dev \
  libavahi-client-dev libssl-dev libsoxr-dev \
  libavutil-dev libavcodec-dev libavformat-dev \
  libmosquitto-dev
```

Sous Debian 13 `trixie`, Shairport demande également `systemd-dev`. Vérifie d'abord ce que ferait APT :

```bash
sudo apt install --dry-run --no-install-recommends systemd-dev
```

Si aucune suppression ou rétrogradation importante n'est proposée :

```bash
sudo apt install -y --no-install-recommends systemd-dev
```

En cas de proposition inhabituelle, ne confirme pas et conserve la sortie.

## 2. Télécharger et compiler

```bash
mkdir -p /home/jukebox/src
cd /home/jukebox/src
git clone --depth 1 https://github.com/mikebrady/shairport-sync.git
cd shairport-sync
autoreconf -fi
./configure \
  --sysconfdir=/etc \
  --with-alsa \
  --with-soxr \
  --with-avahi \
  --with-ssl=openssl \
  --with-systemd-startup \
  --with-ffmpeg \
  --with-mqtt-client
make -j1
sudo make install
```

`make -j1` est volontaire : il réduit le risque de manquer de mémoire sur le Pi 2.

## 3. Vérifier les fonctions compilées

```bash
shairport-sync -V
```

La chaîne doit mentionner au minimum ALSA, Avahi, metadata et MQTT. Si `mqtt` est absent, ne continue pas.

## 4. Configurer Shairport

```bash
sudo cp /etc/shairport-sync.conf /etc/shairport-sync.conf.original
sudo nano /etc/shairport-sync.conf
```

Remplace le contenu par :

```conf
general =
{
  name = "Jukebox";
  output_backend = "alsa";
  interpolation = "auto";
  default_airplay_volume = -12.0;
  volume_range_db = 30;
};

alsa =
{
  output_device = "plughw:CARD=Audio,DEV=0";
};

metadata =
{
  enabled = "yes";
  include_cover_art = "yes";
  cover_art_cache_directory = "/tmp/shairport-sync/.cache/coverart";
  progress_interval = 1.0;
};

sessioncontrol =
{
  active_state_timeout = 10.0;
};

mqtt =
{
  enabled = "yes";
  hostname = "127.0.0.1";
  port = 1883;
  topic = "jukebox/shairport";
  publish_raw = "yes";
  publish_parsed = "yes";
  publish_cover = "yes";
  publish_retain = "no";
  enable_remote = "yes";
};
```

Si ton DAC porte un autre nom dans `aplay -L`, utilise ce nom exact. Ne remplace pas cette valeur par `default`.

## 5. Activer le service système

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now shairport-sync
sudo systemctl status shairport-sync --no-pager
```

Il doit être `active (running)`.

Si le service ne peut pas ouvrir ALSA :

```bash
systemctl show shairport-sync -p User
journalctl -u shairport-sync -n 100 --no-pager
```

Ne crée pas parallèlement un service utilisateur : une seule instance Shairport doit fonctionner.

## 6. Tester AirPlay

1. vérifie que l'iPhone est connecté au même réseau que le Pi ;
2. lance une chanson dans YouTube Music ;
3. ouvre le sélecteur AirPlay ;
4. sélectionne `Jukebox` ;
5. vérifie le son et le volume.

Pour suivre les logs :

```bash
journalctl -u shairport-sync -f
```

## 7. Tester les métadonnées MQTT

```bash
mosquitto_sub -h 127.0.0.1 -v -t 'jukebox/shairport/#'
```

Change de morceau. Tu devrais voir notamment `title`, `artist`, `album`, `play_start`, `active_start` et éventuellement la pochette binaire.

## 8. Tester les commandes vers l'iPhone

Pendant la lecture :

```bash
mosquitto_pub -h 127.0.0.1 \
  -t 'jukebox/shairport/remote' \
  -m 'playpause'
```

Puis :

```bash
mosquitto_pub -h 127.0.0.1 -t 'jukebox/shairport/remote' -m 'nextitem'
mosquitto_pub -h 127.0.0.1 -t 'jukebox/shairport/remote' -m 'previtem'
```

Ces commandes dépendent aussi du client AirPlay et de YouTube Music. Si elles ne fonctionnent pas mais que l'audio fonctionne, le problème ne vient pas du Pi 2.

---

# Phase 6 — Installer le code source de l'application

Le dépôt complet doit se trouver dans `/home/jukebox/src/jukebox-app`. La release exécutable sera ensuite installée séparément dans `/opt/jukebox`.

## 1. Préparer le répertoire source

```bash
mkdir -p /home/jukebox/src/jukebox-app
```

## 2. Copier le projet depuis le Mac

Depuis le Mac, adapte le chemin local :

```bash
rsync -av --delete \
  --exclude '_build' \
  --exclude 'deps' \
  --exclude 'assets/node_modules' \
  /chemin/vers/application-jukebox/ \
  jukebox@jukebox.local:/home/jukebox/src/jukebox-app/
```

Si le projet est hébergé dans Git, tu peux à la place le cloner directement :

```bash
mkdir -p /home/jukebox/src
git clone URL_DU_DEPOT /home/jukebox/src/jukebox-app
```

N'ajoute jamais de token directement dans l'URL.

## 3. Vérifier le dépôt fourni par Fable

```bash
cd /home/jukebox/src/jukebox-app
grep -n 'app:' mix.exs | head
grep -n 'elixir:' mix.exs | head
find ops docs rel native -maxdepth 3 -type f -print 2>/dev/null | sort
```

Le guide utilise `jukebox` comme nom de release. L'application n'utilise pas de base de données : PostgreSQL, Ecto et les migrations ne font pas partie de cette installation.

---

# Phase 7 — Installer Elixir et compiler une release ARMv7

Une release compilée sur macOS, x86_64 ou ARM64 ne peut pas fonctionner sur ce Pi. Elle doit contenir une VM Erlang Linux `armhf/armv7` compatible.

## 1. Installer Elixir et Erlang

```bash
sudo apt install -y elixir erlang-dev
elixir --version
```

Sur Debian 13, la version fournie est normalement Elixir 1.18.x avec Erlang/OTP 27.x. Compare-la à `mix.exs`, `.tool-versions` ou `mise.toml`.

Si la contrainte n'est pas respectée, arrête-toi : ne modifie pas artificiellement `mix.exs`. Il faudra produire la release ARMv7 avec la bonne paire Erlang/Elixir.

## 2. Installer Hex et Rebar

```bash
mix local.hex --force
mix local.rebar --force
```

## 3. Installer Node uniquement si le projet en a besoin

Si `assets/package.json` existe et que les alias Mix lancent `npm` :

```bash
sudo apt install -y nodejs npm
```

Si l'application utilise uniquement les wrappers `esbuild` et `tailwind` d'Elixir, cette installation peut être inutile.

## 4. Compiler et lancer les tests

```bash
cd /home/jukebox/src/jukebox-app
mix deps.get
mix compile --warnings-as-errors
MIX_ENV=test mix test
```

Le Pi 2 peut mettre longtemps. Ne ferme pas la session pendant la compilation.

Certains nouveaux tests des commandes physiques utilisent des délais courts. Fable a assoupli les plus serrés, mais un échec lié au temps sur le Pi 2 n'est pas à lui seul la preuve d'une erreur fonctionnelle. **N'ignore pas l'échec et ne poursuis pas automatiquement le déploiement** : conserve le nom du test, le message complet et la seed ExUnit, puis envoie-les à Fable. Ne désactive pas les tests et n'augmente pas arbitrairement leurs délais. Le diagnostic doit distinguer lenteur matérielle, dépendance manquante et vraie régression. Le même principe s'applique aux mises à jour en fin de guide.

`mix test` inclut aussi les suites Python matérielles. Pour isoler celles-ci lors d'un diagnostic, sans remplacer les tests complets :

```bash
cd /home/jukebox/src/jukebox-app
python3 -m unittest discover -s test/hardware -p 'test_*.py'
```

Si le processus est tué faute de mémoire, crée temporairement 1 Go de swap :

```bash
sudo fallocate -l 1G /swapfile-build
sudo chmod 600 /swapfile-build
sudo mkswap /swapfile-build
sudo swapon /swapfile-build
free -h
```

Après la compilation complète, retire ce swap temporaire :

```bash
sudo swapoff /swapfile-build
sudo rm /swapfile-build
```

## 5. Construire les assets et la release

### Limite importante de Tailwind sur le Pi 2

Tailwind CSS 4 ne fournit pas de binaire Linux ARMv7. Si l'application utilise Tailwind 4, `mix assets.deploy` échouera sur le Pi avec une URL se terminant par `tailwindcss-linux-armv7`.

Dans ce cas, construis les assets sur le Mac :

```bash
cd /chemin/vers/application-jukebox
MIX_ENV=prod mix deps.get --only prod
MIX_ENV=prod mix assets.deploy
rsync -av priv/static/ jukebox@jukebox.local:/home/jukebox/src/jukebox-app/priv/static/
```

Les fichiers de `priv/static` sont indépendants de l'architecture. En revanche, la release Erlang doit toujours être compilée sur le Pi ARMv7.

Sur le Pi :

```bash
cd /home/jukebox/src/jukebox-app
MIX_ENV=prod mix deps.get --only prod
MIX_ENV=prod mix compile
MIX_ENV=prod mix release --overwrite
```

Si le dépôt n'utilise pas Tailwind 4 et que `mix assets.deploy` fonctionne réellement sur ARMv7, il est possible de lancer cette commande sur le Pi avant `mix release`. Ne la relance pas sur le Pi lorsque les assets ont déjà été générés sur le Mac.

Trouve son nom :

```bash
find _build/prod/rel -mindepth 1 -maxdepth 1 -type d -printf '%f\n'
```

Puis vérifie qu'elle est bien construite sur le Pi :

```bash
file _build/prod/rel/jukebox/erts-*/bin/beam.smp
```

La sortie doit correspondre à un exécutable ELF 32 bits ARM.

## 6. Installer la release

```bash
sudo mkdir -p /opt/jukebox
sudo rsync -a --delete \
  --filter='P /bin/jukebox_audio_tap' \
  --filter='P /bin/jukebox_audio_analyzer' \
  /home/jukebox/src/jukebox-app/_build/prod/rel/jukebox/ \
  /opt/jukebox/
sudo chown -R jukebox:jukebox /opt/jukebox
```

Adapte `jukebox` si le vrai nom est différent. Cette étape est celle d'une première installation. Pour remplacer une application déjà en service, utilise la procédure avec sauvegarde en fin de guide. Les filtres protègent d'éventuels exécutables audio installés séparément ; ils n'installent pas un analyseur absent.

---

# Phase 8 — Configurer Phoenix comme service

## 1. Générer le secret Phoenix

```bash
cd /home/jukebox/src/jukebox-app
mix phx.gen.secret
```

Conserve cette valeur sans la publier.

## 2. Installer les fichiers fournis par le dépôt

Le dépôt contient déjà le fichier d'environnement et l'unité `systemd` adaptés à l'application. Utilise-les : ne recrée pas un service générique à la main.

Repère-les si nécessaire :

```bash
cd /home/jukebox/src/jukebox-app
find ops -type f \( -name 'jukebox.env*' -o -name 'jukebox.service*' \) -print
```

Lors d'une première installation seulement, installe le modèle d'environnement fourni sous le chemin définitif. Si `/etc/jukebox/jukebox.env` existe déjà, conserve-le et modifie uniquement les variables nécessaires : ne recopie pas le modèle par-dessus tes secrets et réglages audio.

```bash
sudo install -d -m 755 /etc/jukebox
# Adapte uniquement le chemin source si find a affiché un sous-répertoire différent.
sudo install -m 600 ops/jukebox.env.example /etc/jukebox/jukebox.env
sudo nano /etc/jukebox/jukebox.env
```

Dans ce fichier, remplace les valeurs d'exemple, notamment :

```text
PHX_SERVER=true
PHX_HOST=localhost
PORT=4000
SECRET_KEY_BASE=COLLER_ICI_LE_SECRET
```

Conserve les variables MQTT et jukebox déjà présentes dans le modèle. Il ne faut ni `DATABASE_URL`, ni configuration PostgreSQL, ni commande de migration.

Protège le fichier :

```bash
sudo chown root:root /etc/jukebox/jukebox.env
sudo chmod 600 /etc/jukebox/jukebox.env
```

Installe ensuite le service fourni par le dépôt :

```bash
sudo install -m 644 ops/jukebox.service.example /etc/systemd/system/jukebox.service
sudo systemctl daemon-reload
```

Vérifie les points importants :

```bash
sudo systemctl cat jukebox
```

Le service doit utiliser `/opt/jukebox`, s'exécuter comme `jukebox` et charger `EnvironmentFile=/etc/jukebox/jukebox.env`. Le fichier source porte bien le suffixe `.example` ; le fichier installé et le nom du service ne le portent pas. Si tu as déjà personnalisé l'unité installée, compare-la au modèle et sauvegarde-la avant de la remplacer ; ne perds pas ces modifications en rejouant cette étape.

## 3. Démarrer Phoenix

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now jukebox
sudo systemctl status jukebox --no-pager
curl --fail http://127.0.0.1:4000/ >/dev/null && echo 'Phoenix OK'
```

En cas d'erreur :

```bash
journalctl -u jukebox -n 150 --no-pager
```

---

# Phase 9 — Démarrer sur la console et lancer Chromium en mode kiosk

Le Pi doit démarrer sur une console texte avec ouverture automatique de la session `jukebox`. Cette session lance ensuite X11, Openbox et Chromium. Il ne faut pas démarrer un bureau Wayfire/Labwc ni afficher un écran de connexion graphique.

## 1. Forcer le démarrage console avec autologin

```bash
sudo raspi-config nonint do_boot_behaviour B2
sudo systemctl set-default multi-user.target
systemctl get-default
```

La dernière commande doit afficher :

```text
multi-user.target
```

Vérifie s'il existe encore un gestionnaire de connexion graphique :

```bash
systemctl status display-manager --no-pager
```

Sur Raspberry Pi OS Lite, l'unité est normalement absente. Si la machine affiche malgré tout un écran de connexion et que la commande identifie `lightdm.service`, désactive-le :

```bash
sudo systemctl disable lightdm.service
```

Ne lance pas `lightdm`, Wayfire, Labwc ou le bureau Raspberry Pi en parallèle du kiosk.

## 2. Créer le script X11

```bash
nano /home/jukebox/.xinitrc
```

Ajoute :

```bash
#!/bin/sh

xset +dpms
xset dpms 0 0 0
xset s off
xset s noblank
xsetroot -solid black

unclutter -idle 0.2 -root &
openbox-session &

until curl --max-time 2 --fail --silent http://127.0.0.1:4000/ >/dev/null; do
  sleep 1
done

# Réappliquer après le lancement de la session, sans forcer le réveil.
xset s off
xset s noblank
xset +dpms
xset dpms 0 0 0

exec chromium \
  --ozone-platform=x11 \
  --kiosk \
  --noerrdialogs \
  --no-first-run \
  --disable-infobars \
  --disable-session-crashed-bubble \
  --disable-background-networking \
  --disable-component-update \
  --disable-features=Translate \
  --renderer-process-limit=2 \
  --disk-cache-size=52428800 \
  --media-cache-size=52428800 \
  --autoplay-policy=no-user-gesture-required \
  http://127.0.0.1:4000/
```

Puis :

```bash
chmod +x /home/jukebox/.xinitrc
```

Ne rajoute pas `--disable-gpu` : le Pi 2 a besoin de son accélération graphique pour afficher correctement l'interface.

## 2 bis. Empêcher la veille automatique, conserver le bouton Power

Les boutons Xin-Mo sont lus côté serveur : ils ne sont pas nécessairement considérés comme une activité clavier/souris par X11. Il faut donc désactiver explicitement ses délais d'inactivité, même lorsque la musique ou les animations continuent.

Depuis SSH **comme `jukebox`**, avec la session graphique démarrée et le jukebox éveillé, applique immédiatement :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset s off
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset s noblank
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset +dpms
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset dpms 0 0 0
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset q
```

Dans la sortie, vérifie : `Screen Saver` avec `timeout: 0`, puis `DPMS` avec `Standby: 0`, `Suspend: 0`, `Off: 0` et **`DPMS is Enabled`**. Les trois zéros désactivent les délais automatiques, pas les commandes explicites du bouton Power. **N'utilise pas `xset -dpms`**, qui désactiverait aussi ce mécanisme.

Si l'écran est déjà endormi alors que le contrôleur indique `awake`, tu peux le réveiller pour ce test :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset dpms force on
```

Pour conserver les réglages aux prochains démarrages, mets les quatre lignes `xset` dans `/home/jukebox/.xinitrc`, comme dans le bloc complet ci-dessus, **avant** `exec chromium`. Aucune commande placée après cet `exec` ne sera exécutée. Pas besoin de redémarrer pour le test immédiat ; vérifie de nouveau `xset q` après le prochain démarrage, puis après quelques minutes sans toucher aux commandes.

Si l'écran se rendort malgré ces réglages, ne suppose pas que DPMS est nécessairement en cause :

1. Lis le mode du contrôleur avec `sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py status`. Si le mode est `standby`, examine le bouton Power et les journaux du contrôleur : ce n'est pas un simple délai X11. Ne compense pas par un réveil forcé périodique.
2. Refais `xset q`. Si les délais sont redevenus non nuls, un autre programme réécrit les réglages. Cherche un économiseur ou gestionnaire d'énergie restant de l'ancien bureau :

```bash
pgrep -a -f 'xscreensaver|light-locker|xfce4-power-manager|lxqt-powermanagement|powerdevil'
grep -RnsE 'xset|screensaver|power-manager|powermanagement' \
  /home/jukebox/.config/openbox /etc/xdg/openbox /etc/X11/xinit 2>/dev/null
```

3. Identifie son autostart avant de le désactiver ; ne tue pas tous les processus graphiques et ne supprime pas globalement les réglages du bureau.
4. Si le mode reste `awake` et tous les délais restent à zéro, vérifie si X11/Chromium est toujours actif, si l'écran affiche « aucun signal », et s'il possède une minuterie propre dans son menu. Un souci de câble/adaptateur ou une perte du signal n'est pas une veille logicielle.

Le résultat attendu est : **aucune extinction pour inactivité, mais une veille/réveil toujours possible via Power**. Le contrôle de luminosité `xrandr` reste indépendant.

## 3. Lancer X automatiquement uniquement sur la console locale

```bash
nano /home/jukebox/.bash_profile
```

Ajoute :

```bash
if [ -z "$DISPLAY" ] && [ "${XDG_VTNR:-0}" = "1" ]; then
  exec startx
fi
```

Cette condition ne lance pas Chromium dans les connexions SSH.

Corrige les propriétaires et permissions :

```bash
sudo chown jukebox:jukebox /home/jukebox/.bash_profile /home/jukebox/.xinitrc
chmod 644 /home/jukebox/.bash_profile
chmod 755 /home/jukebox/.xinitrc
```

## 4. Tester les exécutables avant de redémarrer

```bash
command -v startx
command -v openbox-session
command -v chromium
systemctl is-active jukebox
curl --fail http://127.0.0.1:4000/ >/dev/null && echo 'Phoenix OK'
```

Les trois premières commandes doivent afficher un chemin et les deux dernières validations doivent réussir.

## 5. Tester le démarrage complet

```bash
sudo reboot
```

Résultat attendu :

1. Linux démarre ;
2. la console ouvre automatiquement la session `jukebox` ;
3. Shairport, Mosquitto et Phoenix démarrent ;
4. X11 et Openbox se lancent ;
5. Chromium attend que Phoenix réponde ;
6. l'interface apparaît en plein écran.

Le Pi 2 peut mettre une à deux minutes avant d'afficher l'application.

Si un écran de connexion apparaît encore :

```bash
systemctl get-default
sudo systemctl cat getty@tty1.service
systemctl status display-manager --no-pager
```

Si tu te connectes manuellement à un bureau graphique, `.bash_profile` n'est pas utilisé pour lancer `startx` : il est donc normal que le Chromium du guide ne démarre pas dans cette session. Il faut corriger l'autologin console, pas ajouter un deuxième autostart Chromium au bureau.

Pour dépanner avec un clavier lorsque le kiosk est affiché, utilise `Ctrl+Alt+F2`, connecte-toi sur la seconde console, puis `Ctrl+Alt+F1` pour revenir au kiosk. Depuis SSH, les logs utiles sont :

```bash
journalctl -b -u getty@tty1 --no-pager
journalctl -b --no-pager | grep -iE 'startx|xorg|openbox|chromium'
```

## 6. Vérifier la mémoire

Depuis SSH :

```bash
free -h
ps -eo pid,comm,rss,%mem --sort=-rss | head -n 15
df -h /
```

Si Chromium est lent :

- retire les flous CSS continus et les animations WebGL ;
- réduis la taille des pochettes côté application ;
- conserve uniquement les animations `opacity` et `transform` ;
- teste une résolution 1280 × 720 ;
- vérifie que le système n'utilise pas continuellement le swap.

---

# Phase 10 — Activer les animations audio-réactives

Cette phase ajoute une copie du PCM joué par Shairport Sync. Le son continue vers le DAC USB ; un analyseur natif calcule le volume, les basses, les attaques, les pulsations et le tempo, puis transmet uniquement ces nombres à Phoenix.

```mermaid
flowchart TD
    S["Shairport Sync"] --> T["ALSA jukebox_tap"]
    T --> D["DAC USB → amplificateur"]
    T --> N["Analyseur natif aubio"]
    N -->|"socket locale"| P["Phoenix"]
    P -->|"audio-frame"| C["Chromium"]
```

La copie ALSA arrive en retard d'environ un tampon. C'est pourquoi `buffer_size = 8820` est obligatoire au départ et `AUDIO_VISUAL_DELAY_MS` vaut `0` sur le Pi. Ces valeurs devront être validées sur le matériel.

## 1. Déployer la version comprenant l'analyseur

Après avoir copié la nouvelle version du dépôt dans `/home/jukebox/src/jukebox-app`, reconstruis la release selon la Phase 7. Pour une mise à jour déjà compilable sur le Pi :

```bash
cd /home/jukebox/src/jukebox-app
export MIX_ENV=prod
mix deps.get --only prod
mix compile
# Ne lance mix assets.deploy ici que si les assets ne sont pas en Tailwind 4 ARMv7.
mix release --overwrite
sudo systemctl stop jukebox
sudo rsync -a --delete \
  --filter='P /bin/jukebox_audio_tap' \
  --filter='P /bin/jukebox_audio_analyzer' \
  _build/prod/rel/jukebox/ /opt/jukebox/
sudo chown -R jukebox:jukebox /opt/jukebox
sudo systemctl start jukebox
```

Si Tailwind 4 est utilisé, génère d'abord `priv/static` sur le Mac comme indiqué dans la Phase 7. Pour une installation déjà en service, effectue la sauvegarde et les contrôles de la procédure « Mise à jour de l'application » avant de remplacer la release. Pour la livraison WLED seule, suis le document dédié : ne réinstalle pas le tap audio déjà fonctionnel.

## 2. Sauvegarder la configuration actuelle

```bash
sudo cp -p /etc/shairport-sync.conf /etc/shairport-sync.conf.before-jukebox-tap
sudo cp -p /etc/jukebox/jukebox.env /etc/jukebox/jukebox.env.before-jukebox-tap
```

Vérifie que le son AirPlay fonctionne encore directement sur le DAC avant de poursuivre.

## 3. Installer les dépendances, compiler et tester

```bash
sudo apt update
sudo apt install -y build-essential pkg-config libaubio-dev alsa-utils
cd /home/jukebox/src/jukebox-app
make -C native/jukebox_audio_analyzer
make -C native/jukebox_audio_analyzer test
```

Ne continue pas si un test échoue. Vérifie aussi :

```bash
native/jukebox_audio_analyzer/build/jukebox_audio_analyzer --version
```

Si le compilateur ARMv7 refuse les options CPU du Makefile :

```bash
make -C native/jukebox_audio_analyzer clean
make -C native/jukebox_audio_analyzer ARCH_CFLAGS=
make -C native/jukebox_audio_analyzer test
```

## 4. Installer le tap ALSA

```bash
cd /home/jukebox/src/jukebox-app
sudo sh ops/audio/install-audio-tap.sh
```

Le script installe l'analyseur et son wrapper dans `/opt/jukebox/bin`, crée le groupe `jukebox-audio`, prépare `/run/jukebox` à chaque démarrage et installe le périphérique ALSA `jukebox_tap`. Il ne change pas encore la sortie utilisée par Shairport.

Vérifie :

```bash
aplay -L | grep -A1 '^jukebox_tap'
ls -ld /run/jukebox
id shairport-sync
```

Résultats attendus :

- `jukebox_tap` apparaît ;
- `/run/jukebox` appartient à `jukebox:jukebox-audio` ;
- l'utilisateur `shairport-sync` appartient au groupe `jukebox-audio`.

Si Shairport utilise un autre utilisateur ou si le DAC porte un autre nom :

```bash
systemctl show -p User shairport-sync
sudo SHAIRPORT_USER=UTILISATEUR_REEL \
  JUKEBOX_DAC='plughw:CARD=Audio,DEV=0' \
  sh ops/audio/install-audio-tap.sh
```

## 5. Activer la réception dans Phoenix

Édite le fichier réellement utilisé par le service :

```bash
sudo nano /etc/jukebox/jukebox.env
```

Ajoute ou modifie :

```text
AUDIO_REACTIVE_ENABLED=true
AUDIO_REACTIVE_SOURCE=native
AUDIO_ANALYSIS_SOCKET=/run/jukebox/audio-analysis.sock
AUDIO_ANALYSIS_PUBLISH_RATE=20
AUDIO_VISUAL_DELAY_MS=0
AUDIO_BEAT_CONFIDENCE_THRESHOLD=0.45
```

Puis :

```bash
sudo systemctl restart jukebox
journalctl -u jukebox -n 30 --no-pager | grep audio
sudo ls -l /run/jukebox
```

La socket `audio-analysis.sock` doit appartenir à `jukebox:jukebox-audio` et être accessible en écriture par le groupe.

## 6. Tester le tap sans AirPlay

Arrête toute lecture AirPlay, baisse le volume de l'amplificateur puis lance :

```bash
sudo -u shairport-sync speaker-test \
  -D jukebox_tap -c 2 -r 44100 -F S16_LE -t sine -f 440 -l 1
```

Tu dois entendre le son sans message d'erreur de l'analyseur. Vérifie que Phoenix a reçu des trames :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.AudioAnalysis.NativeSource.status())'
```

`received` doit être supérieur à zéro et `rejected` doit rester à zéro.

## 7. Faire passer Shairport par le tap

Édite :

```bash
sudo nano /etc/shairport-sync.conf
```

La section `alsa` doit devenir :

```conf
alsa =
{
  output_device = "jukebox_tap";
  output_format = "S16";
  buffer_size = 8820;
};
```

Ne modifie pas les réglages de volume de la section `general` lors de cette bascule :

```conf
default_airplay_volume = -12.0;
volume_range_db = 30;
```

Puis :

```bash
sudo systemctl restart shairport-sync
systemctl is-active shairport-sync
journalctl -u shairport-sync -n 50 --no-pager
```

Si Shairport ne démarre plus ou si le son a disparu, reviens immédiatement au DAC direct :

```bash
sudo sh /home/jukebox/src/jukebox-app/ops/audio/rollback-audio-tap.sh
```

## 8. Tester avec de la musique

Depuis l'iPhone, lance une musique AirPlay. Dans les modes d'animation autres que `calm` :

- les vagues doivent suivre le volume ;
- la pochette et son halo doivent réagir aux basses ;
- les ampoules doivent diminuer dans les passages calmes ;
- les modes `chase` et `party` doivent avancer sur les pulsations détectées lorsque la confiance est suffisante ;
- sinon, le tempo fixe existant doit prendre le relais.

Pendant la lecture :

```bash
pgrep -af jukebox_audio_analyzer
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.AudioAnalysis.NativeSource.status())'
```

## 9. Régler la latence et la confiance

Commence avec :

```text
buffer_size = 8820
AUDIO_VISUAL_DELAY_MS=0
AUDIO_BEAT_CONFIDENCE_THRESHOLD=0.45
```

Teste avec un métronome ou une musique aux attaques nettes.

- Si l'image réagit après le son, réduis progressivement `buffer_size` : `8820`, puis `8000`, puis `7400`. Redémarre Shairport après chaque changement. Ne descends pas sous environ `7350`. Remonte immédiatement si le son saccade ou si Shairport refuse de démarrer.
- Si l'image réagit avant le son, augmente `AUDIO_VISUAL_DELAY_MS` par pas de 20 ms, puis redémarre `jukebox`.
- Si un rythme évident reste sur l'animation fixe, baisse le seuil vers `0.30`.
- Si les lumières détectent de faux rythmes, monte le seuil vers `0.60`.

aubio peut parfois détecter un multiple ou une fraction du vrai tempo. Ce n'est pas une panne : l'animation sera régulière mais ne tombera pas nécessairement sur chaque pulsation.

## 10. Surveiller le Pi 2

```bash
ps -o pid,pcpu,rss,etime,cmd \
  -p "$(pgrep -n -f /opt/jukebox/bin/jukebox_audio_analyzer)"
free -h
vmstat 5
journalctl -u shairport-sync --since '1 hour ago' --no-pager \
  | grep -iE 'underrun|xrun|resync|sync error'
```

Objectifs : analyseur sous environ 10 % d'un cœur, moins de 30 Mo de RAM, pas de swap croissant et aucune coupure audio. Si Chromium souffre, baisse `AUDIO_ANALYSIS_PUBLISH_RATE` à `10` et adapte aussi le `--publish-rate` dans la configuration ALSA fournie par le dépôt.

## 11. Retour arrière complet

Retour immédiat au DAC direct :

```bash
sudo sh /home/jukebox/src/jukebox-app/ops/audio/rollback-audio-tap.sh
```

Suppression du tap si nécessaire :

```bash
sudo sh /home/jukebox/src/jukebox-app/ops/audio/rollback-audio-tap.sh --remove
sudo nano /etc/jukebox/jukebox.env
# AUDIO_REACTIVE_ENABLED=false
sudo systemctl restart jukebox
```

L'application revient automatiquement à l'animation à tempo fixe lorsque l'analyse audio est indisponible.

---

# Phase 11 — Ajouter le bouton Power avec veille rapide et arrêt complet

Le bouton Power possède les comportements suivants :

| Action | Résultat |
| --- | --- |
| appui court lorsque le jukebox fonctionne | entrée en veille logicielle |
| nouvel appui court | sortie de veille en quelques secondes |
| appui maintenu au moins 3 secondes, puis relâché | arrêt Linux complet et propre |
| appui lorsque le Pi est en `HALT` | démarrage complet par GPIO3 |

En veille logicielle, Linux, Phoenix, Chromium, Shairport et le réseau continuent à fonctionner. Les sorties de l'amplificateur et des éclairages sont désactivées ; l'écran reçoit une demande de veille DPMS, dont l'effet réel doit être vérifié avec la liaison HDMI–VGA. La consommation du Pi continue donc, mais la reprise est rapide.

## 1. Libérer GPIO3 et les GPIO de puissance

Avant les changements et les tests, déconnecte l'amplificateur et les éclairages de leurs alimentations. Vérifie les conflits identifiés par Fable :

```bash
grep -nE 'gpio-shutdown|i2c_arm' /boot/firmware/config.txt
systemctl status jukebox-led-power.service --no-pager
```

Si l'ancien service `jukebox-led-power.service` existe, désactive-le et arrête-le : il pilote GPIO17, maintenant réservé à l'amplificateur. Si l'unité est introuvable, cette étape ne s'applique pas.

```bash
sudo systemctl disable --now jukebox-led-power.service
```

Le nouveau contrôleur doit être seul propriétaire de ces GPIO. Il doit aussi pouvoir mesurer la durée d'appui sur GPIO3 : aucune ligne active `dtoverlay=gpio-shutdown` ni `dtparam=i2c_arm=on` ne doit lui réserver cette broche pour un autre usage.

```bash
sudo cp -p /boot/firmware/config.txt "/boot/firmware/config.txt.before-power-$(date +%Y%m%d-%H%M%S)"
sudo nano /boot/firmware/config.txt
```

Si elles sont présentes, commente uniquement les lignes concernées :

```ini
# dtoverlay=gpio-shutdown
# dtparam=i2c_arm=on
```

Si un autre appareil utilise réellement ce bus I2C, fais vérifier le partage des broches avant de poursuivre. Vérifie également les éventuels fichiers inclus si une activation persiste. **Si tu as modifié le boot, redémarre avant d'activer le contrôleur**, puis reconnecte-toi :

```bash
sudo reboot
```

L'installateur avertit de ces conflits mais ne les corrige pas. N'ajoute pas non plus `gpio-poweroff`. Le réveil matériel après un arrêt complet reste assuré par GPIO3.

## 2. Câbler le bouton

Éteins proprement le Pi, attends l'arrêt puis débranche son alimentation avant de toucher aux broches.

Utilise un bouton poussoir momentané normalement ouvert :

| Fonction | GPIO BCM | Broche physique |
| --- | ---: | ---: |
| Power | GPIO3 | 5 |
| Masse | GND | 6 |

Le contact relie simplement la broche 5 à la broche 6 pendant l'appui. Si le bouton possède `COM`, `NO` et `NC`, utilise `COM` et `NO`. Son éclairage 12 V reste sur un circuit totalement séparé.

## 3. Installer le contrôleur fourni par Fable

L'ancienne version du guide demandait de coller un programme Python ici, puis de rédiger son unité systemd. **Ne réutilise plus ces deux blocs** : le dépôt contient maintenant le contrôleur maintenu par Fable et son installateur. Cela évite de réinstaller une version sans publication d'état ni protections contre les commandes tardives.

Commence avec les charges de puissance déconnectées. Copie la version livrée dans le répertoire source et vérifie les fichiers :

```bash
sudo apt install -y python3-gpiozero
cd /home/jukebox/src/jukebox-app
ls -l docs/physical-controls.md
ls -l ops/hardware/jukebox-power-controller.py
ls -l ops/hardware/install-power-controller.sh
less docs/physical-controls.md
```

Quitte `less` avec `q`. Si un fichier manque, récupère la bonne version auprès de Fable avant de continuer. Ne crée pas de deuxième service et ne lance pas le daemon à la main en parallèle du service installé.

L'installateur vérifie puis remplace script et unité, en gardant des copies `*.YYYYMMDD-HHMMSS.bak` à côté des fichiers remplacés. Il installe `/usr/local/sbin/jukebox-power-controller.py` et `/etc/systemd/system/jukebox-power-controller.service`, possédés par root et non modifiables par les autres utilisateurs, recharge systemd et active l'unité au démarrage. Il ne modifie ni `jukebox.env`, ni le boot, ni ALSA/Shairport, ni `/run/jukebox`, ni `/opt/jukebox`. Ne modifie pas les GPIO prévus par ce guide.

## 4. Activer et vérifier le service fourni

L'activation est volontairement explicite : **ajoute `--restart`** pour installer et démarrer/redémarrer la nouvelle version.

```bash
cd /home/jukebox/src/jukebox-app
sudo sh ops/hardware/install-power-controller.sh --restart
sudo systemctl enable jukebox-power-controller
sudo systemctl cat jukebox-power-controller
sudo systemctl status jukebox-power-controller --no-pager
sudo systemctl show jukebox-power-controller \
  -p Type -p WatchdogUSec -p ActiveState -p SubState
sudo -u jukebox cat /run/jukebox-power/state.json
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py status
journalctl -u jukebox-power-controller -b -n 100 --no-pager
```

Sans `--restart`, les fichiers sont installés mais l'ancien contrôleur peut continuer à tourner ; après migration depuis le script initial, `state.json` n'apparaîtra donc pas tant que la nouvelle version n'aura pas démarré. Ne crée pas ce fichier à la main.

L'unité livrée utilise **`Type=notify` et un watchdog de 10 secondes**, pas l'ancien `Type=simple`. `WatchdogUSec` doit correspondre à `10s`. Elle ne comporte plus de dépendance `After=jukebox.service` ou `Wants=jukebox.service` : ne les réintroduis pas. Un service qui reste en `activating` ou redémarre en boucle nécessite la lecture des journaux, pas la suppression du watchdog.

Le service tourne comme `root` pour les GPIO et l'arrêt du système ; **Phoenix reste sous `jukebox`**. La socket locale permet seulement les commandes prévues. Le fichier d'état `/run/jukebox-power/state.json` rend le mode et les sorties consultables par Phoenix ; il réside en RAM. Vérifie qu'il est lisible comme `jukebox` et qu'il évolue lors des transitions, pas seulement qu'il existe.

### Différences volontaires avec l'ancien programme

D'après le retour de livraison de Fable :

| Point | Comportement de la version livrée |
| --- | --- |
| Délai de l'amplificateur | Timer annulable, sans bloquer le traitement du bouton par un `sleep` |
| Attente initiale de Phoenix | Réponse HTTP réussie ou expiration de 90 secondes (`--ready-timeout`), puis `awake` |
| Commande écran `xset` | Exécutée dans un thread séparé, avec une limite de 3 secondes |
| Commande de sortie reçue pendant le démarrage | Intention conservée jusqu'au passage à l'état éveillé, sans allumer immédiatement la lampe |
| Arrêt déjà commencé | Nouvelles commandes refusées |
| Deuxième instance | Démarrage refusé, sans supprimer la socket de l'instance active |
| Supervision | Unité indépendante de Phoenix, `Type=notify`, watchdog |

**Dans le scénario de démarrage sans intervention sur Power, après 90 secondes sans réponse de Phoenix, le contrôleur passe quand même à `awake`.** Il applique les demandes d'éclairage puis programme l'amplificateur 1,5 seconde plus tard si celui-ci est demandé. Ce choix de Fable rend le matériel indépendant de Phoenix ; il ne prouve pas que l'application ou la chaîne audio sont prêtes. Ce délai n'est pas imposé à chaque réveil. Vérifie ce scénario charges déconnectées : arrêter Phoenix seul ne coupe pas durablement l'amplificateur ni les lampes.

Une commande **manuelle envoyée au contrôleur** pendant `booting` ou `standby` peut modifier l'état demandé, appliqué au réveil. En revanche, **Phoenix n'envoie aucune commande des huit boutons si le mode n'est pas `awake`** : leurs appuis sont ignorés, sans rejeu. Pendant `shutting_down`, les commandes de contrôle sont refusées.

### Retour à la version précédente

L'installateur propose `--rollback` pour restaurer ses sauvegardes datées ; la procédure de Fable demande ensuite un **redémarrage explicite**. Ce retour arrière est distinct de celui de la release Phoenix.

Pour un retour à l'ancien script sans API d'état, mets d'abord `JUKEBOX_BUTTONS_ENABLED=false` dans `/etc/jukebox/jukebox.env`, puis redémarre Phoenix. Avec les charges de puissance déconnectées :

```bash
cd /home/jukebox/src/jukebox-app
sudo sh ops/hardware/install-power-controller.sh --rollback
sudo systemctl daemon-reload
sudo systemctl cat jukebox-power-controller
sudo systemctl restart jukebox-power-controller
sudo systemctl status jukebox-power-controller --no-pager
journalctl -u jukebox-power-controller -b -n 100 --no-pager
```

L'ancien script ne produit pas `state.json` : la nouvelle intégration des boutons ne peut alors pas être considérée opérationnelle. N'invente pas d'état pour la débloquer ; réinstalle la nouvelle version avant de réactiver les boutons.

## 5. Commandes locales disponibles

Le même programme sert de client :

```bash
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py status
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py standby toggle
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py disco toggle
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py strip toggle
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py decor toggle
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py extra toggle
```

Les boutons Xin-Mo `Disco + panneau` et `Ruban LED` appellent respectivement les commandes `disco toggle` et `strip toggle` lorsque le backend du ruban est `power`. Le service reste l'unique propriétaire des GPIO de puissance ; Phoenix ne doit pas ouvrir ces GPIO directement.

`status` est une lecture sans modification. Les autres lignes sont des actions : ne les exécute pas toutes pour simplement vérifier. Pour `standby` ou une sortie (`amp`, `disco`, `strip`, `decor`, `extra`), choisis une action `on`, `off` ou `toggle` ; n'écris pas littéralement `on|off|toggle` dans le shell. `shutdown` demande un arrêt complet.

Le client attend un accusé de réception. `echo $?`, immédiatement après une commande, indique :

| Code | Sens | Action |
| ---: | --- | --- |
| `0` | requête traitée | vérifier l'état demandé/appliqué ; pas une mesure physique de l'appareil |
| `2` | refus, arrêt en cours | ne pas tenter de rallumer |
| `3` | réponse trop tardive, résultat incertain | consulter `status` ; **ne pas renvoyer un `toggle` à l'aveugle** |
| `4` | contrôleur injoignable | vérifier service et socket |

Phoenix confirme les lampes en observant l'état publié, pas seulement le code de retour. Sans confirmation sous 2,5 secondes, il indique « non confirmé » sans renvoyer automatiquement la commande.

## 6. Tester d'abord sans charges de puissance

Laisse les MOSFET et l'amplificateur déconnectés pour ce premier test.

1. redémarre le Pi ;
2. attends l'apparition du kiosk ;
3. appuie brièvement : l'écran doit passer en veille ;
4. appuie de nouveau : l'écran doit revenir en quelques secondes ;
5. maintiens le bouton au moins trois secondes, puis relâche-le ;
6. Linux doit effectuer un arrêt propre ;
7. attends l'arrêt complet, puis appuie brièvement ;
8. GPIO3 doit provoquer un démarrage complet.

Logs utiles :

```bash
systemctl status jukebox-power-controller --no-pager
journalctl -u jukebox-power-controller -b --no-pager
```

Si l'écran ne s'éteint pas mais que le service reste actif, teste depuis SSH :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset dpms force off
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset dpms force on
```

Vérifie visuellement le passage en veille puis le réveil, en exécutant les deux commandes séparément. Le succès du réglage `xrandr --brightness` ne valide pas DPMS. Si l'Acer reste allumé, conserve la coupure des lumières et de l'amplificateur et signale ce résultat à Fable. **Le repli par page noire Phoenix n'a pas été implémenté** : il ne faut ni l'attendre ni considérer le test écran comme réussi. Ce serait un développement distinct, qui masquerait l'image sans éteindre le rétroéclairage.

---

# Phase 12 — Installer les huit boutons de commande avec le Xin-Mo

Révision après livraison Fable : 20 novembre 2026. Les corrections concernent aussi les tests de la Phase 7, le service de la Phase 8 et le contrôleur de la Phase 11. Le réglage `xrandr` reste celui validé sur ton **Acer V173 à entrée VGA uniquement**, relié au HDMI du Pi par le câble/adaptateur HDMI–VGA Amazon Basics B0BSKNNPD6. La session X11 utilise `DISPLAY=:0`, le fichier `/home/jukebox/.Xauthority` et la sortie **`HDMI-1`**, active en 1280 × 1024 à environ 60 Hz.

Le Xin-Mo transforme les contacts des huit boutons ordinaires en événements USB. Il libère les GPIO du Pi, mais **ce n'est pas une isolation galvanique** et il ne protège pas contre un branchement accidentel du 12 V sur une entrée.

Le bouton Power reste directement sur GPIO3. Les commandes ordinaires seront lues sous Linux par un adaptateur côté serveur, indépendant de Chromium, puis transmises aux fonctions existantes de Phoenix. La luminosité utilisera **`xrandr --brightness`**, dont le fonctionnement a été confirmé sur ce Pi. On abandonne la piste DDC/CI pour cette installation : aucun diagnostic supplémentaire de l'adaptateur n'est nécessaire.

> Fable annonce maintenant l'intégration terminée. La suite est donc **déployer puis valider**, pas redemander le même développement. Sa livraison et `docs/physical-controls.md` font référence pour les noms et commandes effectivement implémentés. Les comportements ci-dessous restent à vérifier sur le matériel : le retour de Fable ne remplace pas un test des huit boutons, des transitions Power et des permissions sur ton Pi. Les relevés `evtest` et les commandes manuelles `xrandr` ne dépendent pas de Phoenix.

## 1. Répartition des huit actions

Les numéros ci-dessous servent uniquement à identifier les fonctions sur ta façade. Ce ne sont ni les noms gravés sur le Xin-Mo, ni les codes Linux.

| Repère de façade | Fonction | Variable contenant le code Linux |
| --- | --- | --- |
| 1 | morceau précédent | `JUKEBOX_BUTTON_PREVIOUS` |
| 2 | lecture / pause | `JUKEBOX_BUTTON_PLAY_PAUSE` |
| 3 | morceau suivant | `JUKEBOX_BUTTON_NEXT` |
| 4 | boule disco + panneau : marche / arrêt | `JUKEBOX_BUTTON_DISCO_TOGGLE` |
| 5 | ruban LED : marche / arrêt | `JUKEBOX_BUTTON_STRIP_TOGGLE` |
| 6 | mode d'animation suivant | `JUKEBOX_BUTTON_ANIMATION_NEXT` |
| 7 | luminosité de l'image − | `JUKEBOX_BUTTON_BRIGHTNESS_DOWN` |
| 8 | luminosité de l'image + | `JUKEBOX_BUTTON_BRIGHTNESS_UP` |

Choisis huit entrées boutons du Xin-Mo, pas les directions du joystick. Un modèle à deux joueurs peut exposer plusieurs périphériques Linux : pour cette première version, câble les huit contacts sur des entrées appartenant au même périphérique d'événements, à vérifier à l'étape 3. Ne suppose pas que les entrées s'appellent `IN1` à `IN8` : utilise la sérigraphie et la notice de ton modèle.

## 2. Câbler les contacts des boutons

Éteins proprement le Pi, débranche son alimentation et les alimentations des lampes avant de manipuler les fils.

Chaque bouton lumineux possède deux circuits indépendants :

- le contact du poussoir, généralement `COM` et `NO` ;
- l'ampoule ou la LED 12 V, avec `+` et `−`.

Pour chaque commande :

1. branche `NO` sur l'entrée Xin-Mo choisie ;
2. branche `COM` sur une borne commune `GND`/`COM` du Xin-Mo ;
3. ne branche aucune borne lumineuse 12 V au Xin-Mo ;
4. branche les lampes séparément au faisceau Molex 12 V.

Le contact `COM`/`NO` n'a pas de polarité. N'utilise pas `NC`, sinon le bouton apparaîtra en permanence appuyé.

Le bouton Power ne passe pas par le Xin-Mo : son contact relie toujours GPIO3, broche physique 5, à GND, broche 6. Son éclairage 12 V reste indépendant.

## 3. Identifier le périphérique et relever les vrais codes

Rebranche le Xin-Mo en USB et démarre le Pi. Depuis SSH :

```bash
sudo apt update
sudo apt install -y evtest python3-evdev
lsusb
ls -l /dev/input/by-id/
ls -l /dev/input/by-path/
sudo evtest
```

Choisis le périphérique correspondant au Xin-Mo. Il peut porter un nom légèrement différent. Appuie puis relâche chaque bouton, un par un. Exemple **illustratif**, pas le code garanti de ton matériel :

```text
type 1 (EV_KEY), code 304 (BTN_SOUTH), value 1
type 1 (EV_KEY), code 304 (BTN_SOUTH), value 0
```

- `304` serait le code à reporter dans la variable de l'action correspondante.
- `value 1` = appui, `value 0` = relâchement, `value 2` = répétition à ignorer.
- `BTN_SOUTH`, « bouton 1 » ou l'index d'une Gamepad API ne remplacent pas ce nombre.
- Si rien ne s'affiche, vérifie le contact `COM`/`NO` et le périphérique sélectionné.
- Si l'entrée produit `EV_ABS` au lieu de `EV_KEY`, utilise une entrée bouton du Xin-Mo pour cette version.
- Quitte `evtest` avec `Ctrl+C`.

Garde le chemin stable `/dev/input/by-id/...-event-joystick` qui pointe vers le périphérique testé. Ne choisis pas le fichier `...-joystick` sans `event`, ni `/dev/input/js0`. Si `by-id` n'existe pas, utilise le lien `by-path` approprié en conservant le même port USB, ou fais créer une règle udev basée sur les identifiants réellement observés. **L'application refuse un chemin brut `/dev/input/eventN`**, car ce numéro peut changer après redémarrage.

Note les huit codes et le chemin exact. Ne remplis pas les variables avec une suite de nombres devinée.

### Confirmer avec l'outil livré par Fable, sans déclencher d'actions

Le test `evtest` lancé en root ne prouve pas que Phoenix peut lire le périphérique. Le helper livré permet de vérifier les droits de `jukebox` et les mêmes événements que ceux utilisés en production :

```bash
getent group input
sudo usermod -aG input jukebox
read -r -p 'Chemin stable complet du Xin-Mo : ' jukebox_input_device
sudo -u jukebox /usr/bin/python3 \
  /home/jukebox/src/jukebox-app/priv/hardware/xinmo_evdev.py \
  --device "$jukebox_input_device" --diagnose
```

Saisis le vrai lien observé, pas un exemple. Appuie sur les huit boutons puis quitte avec `Ctrl+C`. Le helper affiche nom, identifiants, capacités, `code=` et appuis/relâchements ; il **n'envoie aucune action au jukebox**. À la sortie il imprime un modèle de mapping volontairement vide. Si une entrée affiche un déplacement d'axe, recâble-la sur une borne bouton.

Un Xin-Mo à deux joueurs peut exposer un ou deux périphériques : teste chaque lien, puis câble les huit boutons sur celui retenu. Le helper est aussi embarqué dans la release sous `/opt/jukebox/lib/jukebox-<version>/priv/hardware/xinmo_evdev.py` ; `<version>` est un repère, pas un chemin à copier littéralement. Redémarre Phoenix après modification des groupes pour qu'il bénéficie des nouveaux droits. Les codes `704` à `711` du simulateur sont arbitraires : ne les recopie pas comme codes matériels.

## 4. Régler la luminosité avec xrandr — méthode validée

### 4.1. Ce que ce réglage fait réellement

`xrandr --brightness` assombrit **toute la sortie graphique X11**, donc le kiosk comme les autres fenêtres, en modifiant la rampe gamma. Ce n'est ni une couche noire dans Phoenix, ni une commande du rétroéclairage de l'Acer. Le réglage du menu de l'écran ne change pas et aucune baisse de consommation n'est garantie. Les détails sombres peuvent devenir moins lisibles à faible valeur.

Choisis d'abord une luminosité matérielle confortable avec les boutons de l'Acer. Les boutons du jukebox feront ensuite varier le coefficient logiciel entre **0,3 et 1,0**, par pas de **0,1**. `1.0` signifie « pas d'assombrissement logiciel », pas « rétroéclairage matériel à 100 % ». On évite `0`, qui rendrait l'image noire.

Le backend livré réécrit la rampe gamma et n'est pas prévu pour préserver une correction colorimétrique par canal réglée par un autre outil. Le kiosk n'en applique pas : n'ajoute pas parallèlement un réglage `--gamma` que tu souhaiterais conserver. Un message d'interface « Brightness 70% » désigne le coefficient logiciel `0.7`, pas le rétroéclairage matériel.

La lecture EDID a fonctionné, mais les commandes DDC/CI ont échoué sur la liaison actuelle malgré l'option activée dans le menu. Cela ne prouve pas quelle pièce bloque la communication ; nous n'en avons plus besoin pour ce réglage.

### 4.2. Vérifier la session et la sortie déjà identifiées

Depuis SSH, connecté comme `jukebox`, avec le kiosk démarré et le Pi éveillé :

```bash
sudo apt install -y x11-xserver-utils
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xrandr --query
```

La sortie attendue est `HDMI-1 connected primary 1280x1024...`. Utilise **`HDMI-1`**, pas `HDMI-A-1` ni le nom DRM `card0-HDMI-A-1`. Ne change ni la résolution ni le pilote vidéo.

### 4.3. Commandes manuelles de référence

Si le backend de l'application est déjà actif, il réapplique la valeur demandée environ toutes les dix secondes lorsqu'il constate un écart. Pour tester librement, mets temporairement `JUKEBOX_BRIGHTNESS_BACKEND=disabled` dans `jukebox.env`, redémarre Phoenix, puis restaure `xrandr` et redémarre-le à la fin. Il ne s'agit pas d'une panne si ta commande manuelle est annulée par cette synchronisation.

Assombrir l'image, comme lors de ton test réussi :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  xrandr --output HDMI-1 --brightness 0.7
```

Afficher les propriétés et repérer `Brightness:` dans le bloc `HDMI-1` :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  LC_ALL=C xrandr --verbose
```

Revenir à l'image normale :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  xrandr --output HDMI-1 --brightness 1.0
```

Ces commandes ne nécessitent pas de `sudo`, ne modifient pas les réglages internes de l'écran et ne sont pas persistantes à elles seules. Aucun redémarrage n'est nécessaire pour les tester.

### 4.4. Accès du service et reprise automatique

Phoenix tourne comme la session graphique sous l'utilisateur `jukebox`. Son backend doit transmettre explicitement `DISPLAY=:0` et `XAUTHORITY=/home/jukebox/.Xauthority` au processus `xrandr` : un service systemd ne les hérite pas automatiquement du bureau.

Pour le Xin-Mo seulement, si cet accès n'est pas déjà configuré :

```bash
sudo usermod -aG input jukebox
id jukebox
```

Le groupe `input` donne un accès étendu aux périphériques d'entrée : il est réservé ici au compte dédié. Redémarre le service après modification des groupes ; reconnecte-toi pour actualiser ceux du shell SSH. Ne donne pas un accès universel aux périphériques.

Le backend `xrandr` ne nécessite ni groupe `i2c`, ni module `i2c-dev`, ni câblage GPIO supplémentaire. Les anciens paquets DDC peuvent rester installés ; cette mise à jour ne demande aucune suppression ni modification du boot. Ne touche pas à GPIO3, réservé à Power.

Le comportement à valider dans la version livrée est le suivant : l'intégration attend la disponibilité de X11 sans bloquer Phoenix, puis applique le coefficient par défaut. Elle garde ensuite la valeur demandée **en mémoire côté serveur**, même si Chromium est fermé. Au réveil ou après redémarrage de X11, elle la réapplique une fois la session disponible. En veille, elle n'envoie pas de commandes de luminosité et ne réveille pas l'écran.

Par défaut, un **redémarrage complet de Phoenix ou du Pi** repartira à `1.0`. Pour démarrer plus sombre, configure par exemple `JUKEBOX_BRIGHTNESS_DEFAULT=0.7`. La dernière valeur utilisée n'est pas sauvegardée sur la microSD dans cette version ; une simple veille conserve la valeur en mémoire.

## 5. Architecture de l'intégration à valider

La spécification anglaise a servi de contrat à Fable. Pour vérifier la livraison sur le Pi, conserve ces points de contrôle :

1. Un seul lecteur **evdev côté serveur**, supervisé par Phoenix, avec un helper Python embarqué dans la release et non lu depuis le dossier source.
2. Les huit codes et le chemin du périphérique dans `jukebox.env`, lus à l'exécution.
3. Une action par appui, anti-rebond 80 ms par bouton, aucune répétition lors d'un maintien ; reconnexion USB sans action fantôme.
4. Réutilisation des fonctions existantes de transport et de mode d'animation.
5. Un worker `xrandr` séparé, non bloquant, exécuté comme `jukebox`, avec limites, regroupement des appuis rapides, délai maximal et lecture du coefficient logiciel appliqué.
6. Aucun accès GPIO direct depuis Phoenix : le contrôleur Power reste propriétaire des sorties.
7. État Power consultable et fiable pour bloquer les commandes ordinaires en veille ; aucun appui n'est conservé pour être rejoué au réveil.
8. Simulation et tests sans matériel sur Mac ; validation physique à effectuer ensuite sur le Pi.

| Action physique | Action logicielle attendue |
| --- | --- |
| Previous | commande distante Shairport `previtem` |
| Play/Pause | commande distante Shairport `playpause` |
| Next | commande distante Shairport `nextitem` |
| Disco + panneau | exécuter `/usr/local/sbin/jukebox-power-controller.py disco toggle` |
| Ruban LED | backend choisi explicitement : `power` ou `wled`, jamais les deux à la fois |
| Animation | cycle partagé `calm → waves → chase → party → calm` |
| Luminosité − / + | appeler `xrandr` sur `HDMI-1`, par paliers de `0.1`, entre `0.3` et `1.0` par défaut |

### Publication d'état du nouveau contrôleur

La version livrée publie `/run/jukebox-power/state.json`, propriétaire `root:jukebox`, permissions `0640`, dans un répertoire `0750`. Le fichier est remplacé atomiquement, actualisé au moins une fois par seconde dans `/run` (RAM), et supprimé à l'arrêt du service.

- `mode` : `booting`, `awake`, `standby` ou `shutting_down` ;
- `instance` change à chaque démarrage ; `revision` évolue avec l'état et `heartbeat` avec chaque écriture ;
- `boottime` est comparé au premier nombre de `/proc/uptime` : au-delà de **3 secondes**, l'état est périmé ;
- `outputs` contient, pour chaque sortie, `gpio`, `requested` et `applied`. Ce dernier est le niveau GPIO commandé et relu, pas la preuve qu'une charge consomme du courant.

Phoenix lit l'état deux fois par seconde et avant les décisions. Un propriétaire non sûr, un fichier modifiable par d'autres que root, un lien symbolique, un schéma inconnu, un document invalide ou périmé donnent un mode `unknown`. **Tout mode autre que `awake` bloque les huit boutons.** Ne change pas le propriétaire du fichier en `jukebox`, ne le recrée pas à la main et n'élargis pas ses permissions pour contourner une erreur.

Le service annule les réallumages différés lorsqu'une veille ou un arrêt commence. L'API de commande et le câblage GPIO sont conservés. L'installateur remplace l'ancien script et son unité ; il n'ajoute pas un deuxième gestionnaire Power. Vérifie que cette installation ne modifie pas les permissions du répertoire audio `/run/jukebox` et ne supprime pas sa socket d'analyse.

Tant que la nouvelle version n'est pas réellement démarrée, l'intégration peut indiquer « état Power indisponible » et refuser d'agir. Le client dispose désormais d'un accusé de réception, mais Phoenix attend aussi la confirmation dans l'état publié. Son accès au contrôleur est limité à `disco toggle`, `strip toggle` et, pour WLED, `strip on` ; Phoenix ne réveille jamais lui-même le jukebox.

## 6. Déployer le code livré par Fable

Cette étape utilise **la version livrée par Fable**, avec les charges de puissance déconnectées pour la première validation. Les tests manuels `xrandr`/`evtest` n'en dépendent pas. Si tu as déjà installé et démarré exactement cette version du contrôleur en Phase 11, vérifie son état sans refaire inutilement l'installation ; l'étape 5 concerne une migration ou une nouvelle version.

1. Copie les sources mises à jour dans `/home/jukebox/src/jukebox-app`.
2. Construis les assets sur le Mac si Tailwind 4 est utilisé, puis transfère `priv/static` comme en Phase 7.
3. Construis et installe la release ARMv7 avec la procédure « Mise à jour de l'application » en fin de guide. Ne remplace pas le fichier env par le modèle du dépôt.
4. Vérifie la présence des fichiers livrés et lis la procédure du dépôt :

```bash
cd /home/jukebox/src/jukebox-app
ls -l priv/hardware/xinmo_evdev.py
ls -l ops/hardware/jukebox-power-controller.py
ls -l ops/hardware/install-power-controller.sh
less docs/physical-controls.md
```

5. Installe la mise à jour du contrôleur **avec redémarrage explicite**. L'installateur sauvegarde les anciens fichiers, remplace script et unité, puis l'option `--restart` active la nouvelle version :

```bash
cd /home/jukebox/src/jukebox-app
sudo sh ops/hardware/install-power-controller.sh --restart
sudo systemctl status jukebox-power-controller --no-pager
sudo -u jukebox cat /run/jukebox-power/state.json
journalctl -u jukebox-power-controller -b -n 100 --no-pager
```

Sans `--restart`, l'ancien processus reste en place et peut ne pas produire `state.json`. Si le script manque, récupère la livraison correcte ; s'il échoue, conserve la sortie pour Fable. Ne remets pas `gpio-shutdown`, ne change pas les broches Power et ne recopie pas l'ancienne unité manuelle. La procédure `--rollback` est détaillée en Phase 11 §4 ; elle restaure le contrôleur, pas la release Phoenix.

## 7. Renseigner `/etc/jukebox/jukebox.env`

Fais une copie datée avant modification :

```bash
sudo cp -p /etc/jukebox/jukebox.env "/etc/jukebox/jukebox.env.before-buttons-$(date +%Y%m%d-%H%M%S)"
sudo nano /etc/jukebox/jukebox.env
```

Ajoute ces variables, ou mets à jour leur ligne existante **sans créer de doublons**. Les valeurs vides sont volontaires : remplis-les avec tes relevés, pas avec des exemples supposés universels.

```ini
JUKEBOX_BUTTONS_ENABLED=false
JUKEBOX_BUTTONS_SOURCE=evdev
JUKEBOX_BUTTONS_DEVICE=
JUKEBOX_BUTTONS_DEBOUNCE_MS=80
JUKEBOX_BUTTONS_DEBUG=false

JUKEBOX_BUTTON_PREVIOUS=
JUKEBOX_BUTTON_PLAY_PAUSE=
JUKEBOX_BUTTON_NEXT=
JUKEBOX_BUTTON_DISCO_TOGGLE=
JUKEBOX_BUTTON_STRIP_TOGGLE=
JUKEBOX_BUTTON_ANIMATION_NEXT=
JUKEBOX_BUTTON_BRIGHTNESS_DOWN=
JUKEBOX_BUTTON_BRIGHTNESS_UP=

JUKEBOX_BRIGHTNESS_BACKEND=xrandr
JUKEBOX_XRANDR_OUTPUT=HDMI-1
JUKEBOX_X11_DISPLAY=:0
JUKEBOX_X11_XAUTHORITY=/home/jukebox/.Xauthority
JUKEBOX_BRIGHTNESS_MIN=0.3
JUKEBOX_BRIGHTNESS_MAX=1.0
JUKEBOX_BRIGHTNESS_STEP=0.1
JUKEBOX_BRIGHTNESS_DEFAULT=1.0
JUKEBOX_BRIGHTNESS_TIMEOUT_MS=3000

JUKEBOX_POWER_CLIENT=/usr/local/sbin/jukebox-power-controller.py
JUKEBOX_POWER_STATE_FILE=/run/jukebox-power/state.json
JUKEBOX_STRIP_CONTROL=power
JUKEBOX_WLED_URL=
```

- Dans `JUKEBOX_BUTTONS_DEVICE`, mets le chemin stable exact du Xin-Mo testé.
- Dans chacune des huit variables `JUKEBOX_BUTTON_…`, mets le code décimal observé avec le helper ou `evtest`, entre `0` et `767`. Un champ vide désactive seulement cette action. Un même code ne doit pas servir à deux actions.
- Utilise le backend `xrandr` et les paramètres X11 ci-dessus, validés sur ton installation. `disabled` permet de désactiver uniquement ce réglage en cas de problème.
- Si tu avais suivi l'ancienne version DDC : retire les lignes devenues inutiles `JUKEBOX_DDC_BUS` et `JUKEBOX_DDC_TIMEOUT_MS`, puis remplace le bloc de luminosité entier. Les nouvelles valeurs sont des **coefficients décimaux**, plus des pourcentages : n'utilise pas les anciens `10`, `100` et `5`. Dans le fichier env, écris un point décimal, pas une virgule.
- Garde `JUKEBOX_STRIP_CONTROL=power` pour le premier test. Le mode `wled` exige une configuration supplémentaire en Phase 13.
- Passe enfin `JUKEBOX_BUTTONS_ENABLED=true` quand le contrôleur Power et les correspondances sont prêts.

Précisions du code livré : le backend de luminosité est `disabled` si sa variable est absente ; le modèle ci-dessus l'active explicitement. Les coefficients acceptent au plus trois décimales et doivent vérifier `0 < MIN < MAX <= 1`, `MIN <= DEFAULT <= MAX`, `0 < STEP <= MAX - MIN`. L'anti-rebond accepte `0` à `1000` ms, avec `80` par défaut. `simulated` est réservé au développement/tests, pas à la production. Une valeur invalide désactive uniquement le sous-système concerné, avec une ligne `[hardware] configuration error` dans le journal.

Le `EnvironmentFile` de systemd ne doit pas contenir `export`, de substitutions shell, ni de liste de plusieurs affectations sur une seule ligne. Conserve les réglages Phoenix, les secrets et toutes les variables audio `AUDIO_*` déjà présents.

```bash
sudo systemctl cat jukebox
sudo systemctl restart jukebox
sudo systemctl status jukebox --no-pager
journalctl -u jukebox -n 100 --no-pager
```

Vérifie que le service charge bien `/etc/jukebox/jukebox.env`. `daemon-reload` n'est nécessaire que si une unité systemd a changé, pas pour une simple modification des valeurs du fichier env.

Après déploiement, utilise le diagnostic prévu par l'intégration :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.status(), limit: :infinity, pretty: true)'
```

La réponse comporte `config`, `buttons`, `power`, `lights`, `brightness` et `recent_error`, ainsi que `ambience` avec la nouvelle livraison WLED. Vérifie notamment `power.mode = awake`, la connexion du périphérique, `buttons.missing_codes`, puis `brightness.x11_ready?` et la disponibilité `ready`. La valeur appliquée peut dater de la dernière lecture, jusqu'à dix secondes en régime normal. Aucun secret ni contenu de `.Xauthority` n'est affiché. Il n'y a pas d'endpoint HTTP de commande/diagnostic : en développement seulement, `/dev/simulator`, carte **Physical controls**, montre le même état.

Pour suivre les événements, active temporairement `JUKEBOX_BUTTONS_DEBUG=true`, redémarre Phoenix et consulte :

```bash
journalctl -u jukebox -b --no-pager | grep -E '\[(hardware|buttons|power|brightness)\]'
```

Repasse ensuite le debug à `false` et redémarre le service pour éviter des journaux inutiles.

## 8. Valider les huit actions et leurs limites

Teste d'abord sans charges de puissance, en vérifiant le diagnostic, puis connecte uniquement les circuits matériellement validés en Phase 13.

- Une pression produit exactement une action, même avec deux fenêtres LiveView ouvertes.
- Maintenir le bouton ne provoque aucune rafale ; relâcher permet l'appui suivant.
- Previous, Play/Pause et Next pilotent l'iPhone quand la session accepte ces commandes ; sans session ils indiquent leur indisponibilité.
- Les deux boutons de lumière ne commandent que leur groupe et reflètent l'état remonté par le contrôleur.
- Animation passe au mode suivant et revient au premier après le dernier.
- Luminosité −/+ assombrit toute l'image X11 par pas de `0.1`, respecte les limites `0.3`/`1.0` et ne modifie pas le menu de l'Acer. Vérifie le coefficient avec `xrandr --verbose`.
- Les commandes physiques fonctionnent même si Chromium n'a pas le focus. Un navigateur fermé n'empêche pas les actions serveur.
- Débrancher/rebrancher le Xin-Mo ne bloque ni Phoenix ni la musique et ne déclenche pas un bouton déjà maintenu.
- En veille, les huit boutons sont ignorés ; seul Power réveille. Aucun changement de luminosité n'est envoyé à l'écran endormi.
- À la sortie de veille, le coefficient demandé avant la veille est restauré, pas systématiquement `1.0`. Après redémarrage complet de Phoenix ou du Pi, c'est `JUKEBOX_BRIGHTNESS_DEFAULT` qui est appliqué.

**Luminosité et veille sont deux fonctions séparées.** `xrandr --brightness` règle l'image ; DPMS reste utilisé par Power pour endormir/réveiller l'écran. Ne remplace pas la veille par un coefficient `0`, et ne coupe pas la sortie avec `xrandr --off`. Si la liaison vidéo ne transmet pas DPMS, aucun repli automatique par page noire n'est livré : signale le résultat à Fable. Même si ce repli était ajouté, il n'éteindrait pas le rétroéclairage.

---

# Phase 13 — Commander l'amplificateur et les éclairages

Les GPIO ne fournissent jamais la puissance. Ils ne commandent que l'entrée logique de modules MOSFET compatibles 3,3 V. Les alimentations 5 V, 12 V et 24 V restent séparées et adaptées à leurs charges.

## 1. Règles de sécurité

- place les MOSFET entre la sortie basse tension du bloc d'alimentation et la charge, jamais entre le secteur 230 V et le bloc d'alimentation ;
- ne branche jamais l'amplificateur, une lampe ou un ruban directement sur un GPIO ;
- ne regroupe jamais sur une même sortie des appareils de tensions différentes ;
- vérifie que chaque module, câble et fusible supporte le courant maximal du groupe ;
- éteins et débranche toutes les alimentations avant le câblage ;
- pour des modules actifs à l'état haut, utilise une résistance de rappel de 10 kΩ entre chaque signal de commande et GND : elle impose un niveau bas lorsque le GPIO est en haute impédance. Elle ne peut pas contrer un GPIO qui serait activement maintenu à l'état haut par le logiciel ; l'extinction doit être vérifiée au démarrage et à l'arrêt réels.

Les résistances 10 kΩ à 1 % déjà choisies conviennent.

Ne mets pas cette résistance vers GND sur GPIO3 : le bouton Power utilise son rappel vers 3,3 V. Les résistances ici concernent uniquement les entrées de commande des sorties de puissance.

**Avant de commuter l'amplificateur :** son câble audio le relie aussi au DAC. Un module qui coupe seulement le retour négatif peut être contourné par cette liaison de masse. Le schéma exact du module et de l'ensemble doit donc être validé avant le branchement de puissance ; une commande GPIO correcte ne suffit pas à garantir que l'ampli est effectivement hors tension. Même vigilance pour un appareil USB ayant plusieurs connexions. Ne coupe pas une masse de signal et n'ouvre pas le bloc secteur pour contourner ce problème.

## 2. Brochage de commande recommandé

| Sortie | GPIO BCM | Broche physique | Fonction |
| --- | ---: | ---: | --- |
| Amplificateur | GPIO17 | 11 | autorisation de l'étage de coupure basse tension, après validation de sa topologie et des retours de masse |
| Boule + panneau | GPIO27 | 13 | alimentation 5 V commune au groupe |
| Ruban LED 24 V uniquement | GPIO22 | 15 | MOSFET existant sur l'alimentation du ruban ; contrôleur WLED séparé en 5 V permanent |
| Boutons lumineux + décor 12 V | GPIO23 | 16 | éclairage qui suit l'état général du jukebox |
| Groupe décoratif supplémentaire | GPIO24 | 18 | uniquement si les tubes nécessitent une alimentation ou un groupe distinct |
| Masse logique | GND | 14 ou 20 | référence commune des entrées logiques MOSFET |

GPIO3, broche 5, reste exclusivement réservé au bouton Power.

Pour chaque module :

1. GPIO choisi → entrée `SIG`/`IN` du module ;
2. GND du Pi → GND logique du module ;
3. résistance 10 kΩ entre `SIG` et GND ;
4. alimentation de puissance → entrée puissance du module ;
5. charge → sortie puissance du module.

Un câble Gravity PH2.0 à trois fils peut relier `SIG`, `VCC logique` et `GND` lorsque le module l'exige. Vérifie la sérigraphie du module : ne suppose jamais l'ordre des couleurs du câble.

## 3. État attendu au démarrage et à l'arrêt

Le contrôleur indépendant livré par Fable s'installe en Phase 11 ou se met à jour en Phase 12. Valide la séquence suivante sur le Pi : un HTTP 200 de Phoenix et un délai fixe ne prouvent pas à eux seuls que la chaîne audio est stabilisée.

### Démarrage

1. tous les GPIO de puissance sont initialisés à l'état bas ;
2. le contrôleur démarre indépendamment de Phoenix et attend sa disponibilité, pendant au maximum 90 secondes ;
3. lors du passage à l'état éveillé, l'écran reçoit DPMS `on` et les groupes lumineux demandés sont activés ;
4. l'amplificateur est activé via un timer annulable, avec le délai initial prévu de 1,5 seconde, à valider selon les tests de bruit ;
5. le contrôleur publie son état pour Phoenix pendant les transitions.

Une commande de sortie reçue avant la fin du démarrage est conservée comme intention. **Au bout de 90 secondes sans réponse HTTP de Phoenix, le contrôleur passe à `awake` et applique quand même les demandes**, avec le délai de 1,5 seconde pour l'ampli. Une panne de Phoenix n'est donc pas une inhibition permanente des sorties. La récupération Wi-Fi peut elle aussi provoquer un nouveau boot suivi de cette séquence.

La politique initiale confirmée par la documentation est : ampli, ruban, décor et groupe supplémentaire demandés **allumés** ; disco + panneau demandés **éteints**. Les préférences sont en mémoire seulement : **redémarrer le contrôleur Power ou le Pi rétablit ces valeurs**, alors qu'une veille/reprise conserve les demandes. Ne confonds pas cela avec un simple redémarrage de Phoenix, qui ne redémarre pas le contrôleur indépendant.

### Appui court sur Power

1. le contrôleur place immédiatement l'amplificateur à l'état bas ;
2. toutes les sorties d'éclairage passent à l'état bas ;
3. la sortie HDMI vers l'Acer reçoit la commande DPMS `off`, dont le passage par l'adaptateur VGA doit être testé ;
4. Linux, Phoenix, Chromium, Shairport et le réseau restent actifs ;
5. un nouvel appui restaure les éclairages prévus et l'écran ;
6. l'amplificateur est réactivé après le délai de 1,5 seconde, sauf si une nouvelle veille ou un arrêt a annulé le timer.

### Appui long sur Power

1. maintiens le bouton au moins trois secondes puis relâche-le ;
2. toutes les sorties sont désactivées ;
3. le contrôleur demande `systemctl poweroff` ;
4. Linux synchronise les données et entre en `HALT` ;
5. les sorties ont été désactivées par le contrôleur ; les résistances de rappel couvrent le cas où les GPIO passent en haute impédance ;
6. un nouvel appui sur GPIO3 déclenche un démarrage complet du Pi 2.

Le service `jukebox-power-controller` reste l'unique propriétaire des sorties GPIO. Lorsqu'il reçoit `SIGTERM`, il place toutes les sorties à l'état bas, y compris pendant un arrêt déclenché autrement que par le bouton.

Toute temporisation d'allumage est annulée à l'entrée en veille ou à l'arrêt : vérifie qu'aucun callback tardif ne rallume l'amplificateur. Une fois l'arrêt commencé, les nouvelles commandes sont refusées. L'appel `xset` est séparé du traitement Power et limité à 3 secondes : un problème d'écran ne doit pas immobiliser le bouton. En veille logicielle, l'iPhone peut continuer sa lecture ; couper l'ampli ne met pas automatiquement YouTube Music en pause.

## 4. Cas du ruban WLED

Dans ton montage désormais fonctionnel, **le contrôleur reste alimenté en 5 V et connecté au réseau, même quand les LEDs sont éteintes**. Seule l'alimentation 24 V du ruban est commutée par le MOSFET existant sur GPIO22. Pas de MOSFET supplémentaire à ajouter sur le contrôleur. Ne branche pas le 24 V sur son entrée 5 V, et ne réunis pas les sorties positives des deux alimentations. La mise à jour logicielle ci-dessous ne demande aucune modification de ton câblage validé.

Deux modes restent possibles, sélectionnés explicitement dans `/etc/jukebox/jukebox.env`. **Conserve celui qui fonctionne déjà**, sans le changer pour activer les ambiances :

| Réglage | Appui sur le bouton Ruban | Veille générale |
| --- | --- | --- |
| `JUKEBOX_STRIP_CONTROL=power` | coupe/rétablit le 24 V du ruban via le contrôleur Power | coupe GPIO22 ; avec les ambiances activées, Phoenix demande aussi `on:false` à WLED |
| `JUKEBOX_STRIP_CONTROL=wled` | allume/éteint logiquement les LEDs via l'API WLED ; alimentation du ruban autorisée à l'état éveillé | coupe GPIO22 ; avec les ambiances activées, le processus Lights gère aussi l'extinction WLED et la restauration au réveil |

Le bouton en mode `power` continue de couper le ruban sans réseau WLED. En revanche, la synchronisation des couleurs et du tempo exige une adresse locale WLED accessible **dans les deux modes**. Cette adresse est partagée avec l'adaptateur du bouton en mode `wled`.

Avec les ambiances activées, en mode `power`, Phoenix envoie `on:true` et l'apparence courante lorsque l'état matériel confirme le passage à un ruban alimenté et un Pi éveillé. Les changements ordinaires de couleur ou de vitesse n'envoient jamais `on:true`. En mode `wled`, l'allumage appartient au processus existant `Lights`, pas au coordinateur d'ambiance. Aucun appel réseau ne doit retarder la coupure matérielle.

**Couper le ruban ne redémarre plus WLED.** Il n'y a donc pas de reconnexion Wi-Fi ni de rechargement du preset de boot provoqués par ce bouton. Le preset de démarrage ne concerne qu'un vrai redémarrage du contrôleur lui-même. Une LED témoin encore allumée sur le contrôleur en veille est normale ; le ruban, lui, doit rester éteint. La fermeture de son alimentation, les retours de masse et le maintien du signal de données doivent rester conformes au montage validé ; ne débranche pas à chaud le contrôleur pour faire un test de panne.

L'intégration couleurs/modes/tempo est maintenant livrée, mais reste désactivée par défaut : active-la progressivement en Phase 13 bis. Elle ne commande ni l'ampli, ni le panneau, ni la boule disco, ni la luminosité X11. Ne module pas leur alimentation par PWM pour les synchroniser avec la musique.

## 5. Boutons lumineux 12 V

Les bornes lumineuses des boutons se raccordent au faisceau Molex 12 V, éventuellement derrière le MOSFET commandé par GPIO23. Les contacts `COM`/`NO` restent totalement séparés et vont au Xin-Mo ou à GPIO3 pour Power.

Ne fais jamais entrer le 12 V dans le Xin-Mo ou dans le Raspberry Pi.

## 6. Validation avant de connecter les appareils

Teste d'abord les sorties avec un multimètre ou une petite charge de test adaptée :

1. Pi arrêté : toutes les charges commutées sont coupées ; le contrôleur WLED en 5 V permanent peut rester allumé ;
2. démarrage : aucune sortie ne clignote de façon incontrôlée ;
3. Phoenix prêt : les groupes prévus s'activent ;
4. boutons Disco et Ruban : chacun ne commande que son groupe ;
5. arrêt : ampli et éclairages s'éteignent avant le `HALT` ;
6. redémarrage : la séquence complète recommence proprement.

---

# Phase 13 bis — Synchroniser WLED avec l'application et le tempo

Cette phase correspond à la livraison documentée par Fable dans « LED strip following the screen (WLED) ». Les essais automatisés avec un faux contrôleur et un navigateur ont été annoncés réussis sur Mac ; **les effets, les performances et les transitions sur ton vrai Pi/WLED restent à valider**. La documentation fournie n'est pas une inspection indépendante du dépôt.

## 1. Ce qui est installé, et ce qui ne change pas

`Jukebox.Hardware.Ambience` reçoit la palette de la pochette affichée dans le kiosk, le mode d'animation, l'état de lecture et les estimations de tempo déjà produites par `Jukebox.AudioAnalysis`. Il transmet des commandes HTTP locales au contrôleur WLED. Il n'ouvre pas le flux audio, ne remplace pas l'analyseur, ne touche pas à Shairport et ne pilote aucun GPIO.

Le service Power reste seul propriétaire des sorties matérielles. Un état Power absent, périmé, en veille ou ruban coupé inhibe la synchronisation ordinaire et les lectures périodiques de WLED. L'arrêt ne dépend pas du succès d'une requête réseau. Le contrôleur reste en 5 V permanent, comme décrit en Phase 13 §4.

Ne change pas pour cette mise à jour :

- le type de LEDs, l'ordre RGB/RGBW, le réglage de permutation, le GPIO de données ni la longueur du ruban dans WLED : tes couleurs fonctionnent maintenant ;
- les limites électriques, le câblage, les résistances et les protections ;
- `JUKEBOX_STRIP_CONTROL`, les codes des boutons, les broches du contrôleur Power ;
- la sortie DAC USB, la configuration ALSA, `buffer_size = 8820`, `default_airplay_volume = -12.0` et `volume_range_db = 30` ;
- les réglages X11/kiosk/DPMS et la récupération Wi-Fi du Pi.

Ni firmware WLED audio-réactif, ni microphone, ni nouveau broker MQTT ne sont requis : le tempo provient du Pi. Les anciens presets restent utilisables manuellement, mais **leur import n'est pas nécessaire** à cette intégration. L'application n'en crée ni n'en écrase aucun.

## 2. Connecter WLED au réseau local

Si le contrôleur répond déjà depuis le Pi sur le réseau domestique, passe directement au test de lecture.

Sinon, avec le téléphone :

1. Connecte-toi au point d'accès du contrôleur (par exemple `A1-SLWF-03-AP`, selon son nom réel).
2. Ouvre `http://4.3.2.1`, puis **Config → WiFi Setup**.
3. Renseigne le SSID exact `HENON-box` et son mot de passe, sur le Wi-Fi 2,4 GHz. Ne communique pas le mot de passe dans une capture.
4. Laisse l'adressage DHCP ; ne choisis pas au hasard une adresse IP statique. Tu peux définir le nom mDNS `wled-jukebox` s'il est disponible dans ce firmware.
5. Si ces options sont présentes, conserve un point d'accès de secours lorsqu'il est déconnecté et protège-le par un mot de passe personnel.
6. Enregistre, puis reconnecte le téléphone au Wi-Fi domestique. Retrouve WLED dans les clients de la box et réserve son adresse DHCP pour ce contrôleur.

Le Pi et WLED doivent pouvoir communiquer entre eux : pas de réseau invité avec isolation. Deux points d'accès portant le même SSID ne prouvent pas à eux seuls cette accessibilité ; le test suivant la vérifie. Il n'est pas nécessaire d'ouvrir un port de la box vers Internet.

Sur le Pi, si tu as configuré le nom ci-dessus :

```bash
curl --fail --max-time 5 http://wled-jukebox.local/json/info
curl --fail --max-time 5 http://wled-jukebox.local/json/state
```

Sinon, remplace `wled-jukebox.local` par **l'adresse réelle du contrôleur relevée sur la box**. Si mDNS échoue mais que l'IP fonctionne, utilise cette IP réservée. N'utilise pas `4.3.2.1` dans la configuration normale du Pi et ne confonds pas l'adresse du Pi (vue précédemment en `192.168.1.105`) avec celle de WLED. Ces requêtes ne modifient rien.

Attends une réponse JSON de ton contrôleur avant d'activer la synchronisation. Repère dans `seg` l'identifiant `id` du segment qui contient ton ruban ; le premier est souvent `0`, mais il faut le vérifier. Ne recrée pas les segments pour correspondre à un exemple.

## 3. Déployer la livraison en conservant la fonction désactivée

Pour un jukebox déjà installé, suis `JUKEBOX_MISE_A_JOUR_WLED_FR.md`. La procédure construit les assets sur le Mac et la release ARMv7 sur le Pi, sauvegarde la release et le fichier env, et protège les deux exécutables audio installés séparément dans `/opt/jukebox/bin` contre le nettoyage de `rsync`.

**N'applique pas telle quelle une copie avec `rsync --delete` sans cette protection ou une réinstallation explicite de l'analyseur** : les binaires `jukebox_audio_tap` et `jukebox_audio_analyzer` peuvent être absents de la release Phoenix. Pour cette livraison WLED seule, on les conserve ; on ne relance pas `install-audio-tap.sh`, qui pourrait modifier une configuration audio déjà correcte.

Ne remplace pas `/etc/jukebox/jukebox.env` par le modèle du dépôt et ne réinstalle pas `jukebox.service`. Ne relance pas l'installateur Power si ce composant n'a pas changé. Déploie d'abord avec `JUKEBOX_WLED_AMBIENCE_ENABLED=false`, puis vérifie que l'écran, AirPlay, les boutons et la veille fonctionnent toujours.

## 4. Ajouter les variables réelles de la livraison

Édite `/etc/jukebox/jukebox.env`. Modifie les lignes déjà présentes au lieu de créer des doublons. Une affectation par ligne, sans `export` ; aucun secret existant à remplacer.

Le nom `wled-jukebox.local` ci-dessous n'est utilisable que si le `curl` précédent a réussi avec ce nom. Sinon, mets l'adresse réelle testée, sous forme `http://ADRESSE`, sans `/json`, `/json/state` ni autre chemin.

```ini
JUKEBOX_WLED_AMBIENCE_ENABLED=false
JUKEBOX_WLED_URL=http://wled-jukebox.local
JUKEBOX_WLED_FOLLOW_THEME=true
JUKEBOX_WLED_FOLLOW_TEMPO=false
JUKEBOX_WLED_SEGMENT_ID=0
JUKEBOX_WLED_TRANSITION_MS=1500
JUKEBOX_WLED_DEBOUNCE_MS=250
JUKEBOX_WLED_TIMEOUT_MS=1500
JUKEBOX_WLED_TEMPO_UPDATE_INTERVAL_MS=500
JUKEBOX_WLED_TEMPO_SMOOTHING_MS=2000
JUKEBOX_WLED_TEMPO_HOLD_MS=2000
JUKEBOX_WLED_TEMPO_FALLBACK_MS=3000
JUKEBOX_WLED_TEMPO_MIN_SX_DELTA=3
```

Adapte `SEGMENT_ID` au relevé précédent. **Ne change pas `JUKEBOX_STRIP_CONTROL`** : `power` et `wled` sont tous deux pris en charge. La valeur de `FOLLOW_TEMPO` est volontairement `false` pour le premier essai, bien que sa valeur par défaut dans le code soit `true`.

| Paramètre | Valeurs acceptées / sens |
| --- | --- |
| `AMBIENCE_ENABLED`, `FOLLOW_THEME`, `FOLLOW_TEMPO` | `true` ou `false` |
| `URL` | URL HTTP(S) de base, port facultatif, sans chemin ; obligatoire si activé |
| `SEGMENT_ID` | `0` à `31`, doit désigner un segment existant |
| `TRANSITION_MS` | `0` à `10000`, arrondi par l'intégration à 100 ms |
| `DEBOUNCE_MS` | `0` à `5000` |
| `TIMEOUT_MS` | `200` à `5000` |
| `TEMPO_UPDATE_INTERVAL_MS` | `500` à `10000` |
| `TEMPO_SMOOTHING_MS`, `TEMPO_FALLBACK_MS` | `1` à `60000` |
| `TEMPO_HOLD_MS` | `0` à `60000` |
| `TEMPO_MIN_SX_DELTA` | `1` à `255` |

Les noms abrégés du tableau portent tous le préfixe `JUKEBOX_WLED_`. Une valeur invalide désactive ce sous-système, pas toute l'application ; recherche `[hardware] configuration error` et `ambience` dans le journal. Tant que le commutateur principal est `false`, les autres valeurs ne sont pas validées : un démarrage réussi ne prouve alors pas leur validité.

## 5. Activer les couleurs et les modes, sans tempo

Passe seulement `JUKEBOX_WLED_AMBIENCE_ENABLED=true`, garde `FOLLOW_THEME=true` et `FOLLOW_TEMPO=false`, puis :

```bash
sudo systemctl restart jukebox
sudo systemctl status jukebox --no-pager
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.Ambience.status(), limit: :infinity, pretty: true)'
```

Le jukebox doit être éveillé et le ruban allumé pour observer `sync: active`. Vérifie que `device` désigne ton contrôleur et que `effect.note` ne signale pas de repli. Recharge une fois la page du kiosk si elle utilise encore l'ancien JavaScript : clavier sur le kiosk, `Ctrl+R`, sans ouvrir un deuxième Chromium. Un simple redémarrage de Phoenix ne garantit pas que le navigateur a chargé les nouveaux assets.

La palette vient du **Chromium local connecté à Phoenix via `127.0.0.1`/loopback**, pas d'une page ouverte sur ton téléphone. Après un changement de morceau, l'ancienne palette est conservée 1,5 s pendant la transition. Sans pochette exploitable ou sans palette envoyée par le kiosk pendant 10 s, repli sur citron `#F7D96F`, bleu ciel `#93D5F4`, rose `#E967A1`. Les trois couleurs sont transmises dans un ordre stable, avec le canal blanc logique à zéro. Le résultat est une famille de couleurs proche de l'écran, pas une calibration colorimétrique.

| Mode Phoenix | Effet WLED | ID `fx` | Palette `pal` | Vitesse de base `sx` | Intensité d'effet `ix` |
| --- | --- | ---: | ---: | ---: | ---: |
| `calm` | Solid | 0 | 0 | 40 (sans effet sur la couleur fixe) | 128 |
| `waves` | Colorwaves | 67 | 4 | 45 | 128 |
| `chase` | Chase 3 | 54 | 0 | 70 | 110 |
| `party` | Bpm | 68 | 4 | 85 | 128 |

Ce sont les correspondances de la livraison. Le code lit les listes du firmware ; un effet ou une palette manquants entraînent un repli sur Solid et un diagnostic. **`ix` n'est pas la luminosité générale**. L'application ne touche pas à `bri`, aux limites électriques, aux presets ni aux bornes des segments. Règle dans WLED une luminosité raisonnable pour le premier essai ; il n'existe aucun plafond de luminosité ajouté par Phoenix.

## 6. Activer ensuite la vitesse suivant le tempo

Il faut d'abord que l'analyse audio native de la Phase 10 fonctionne avec une vraie musique. Dans l'env, conserve ou vérifie :

```ini
AUDIO_REACTIVE_ENABLED=true
AUDIO_REACTIVE_SOURCE=native
AUDIO_VISUAL_DELAY_MS=0
```

Ne change pas un `AUDIO_BEAT_CONFIDENCE_THRESHOLD` déjà réglé et validé ; la valeur initiale de la documentation est `0.45`. La source simulée n'est pas acceptée pour cette fonction en production.

Vérifie les trames pendant une lecture, puis active `JUKEBOX_WLED_FOLLOW_TEMPO=true` dans l'env et redémarre Phoenix :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.AudioAnalysis.NativeSource.status())'
# Après modification de JUKEBOX_WLED_FOLLOW_TEMPO :
sudo systemctl restart jukebox
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.Ambience.status(), limit: :infinity, pretty: true)'
```

L'estimation est acceptée pendant la lecture si elle est fraîche (500 ms par défaut), assez confiante et comprise entre 40 et 240 BPM. La vitesse est interpolée entre les points ci-dessous, puis bornée aux valeurs des extrémités :

| Effet | 60 BPM → `sx` | 120 BPM → `sx` | 180 BPM → `sx` |
| --- | ---: | ---: | ---: |
| Colorwaves | 25 | 45 | 75 |
| Chase 3 | 35 | 70 | 120 |
| Bpm | 45 | 85 | 140 |

Ces valeurs sont un premier réglage visuel, pas des vitesses physiques garanties. Le tempo est lissé sur 2 s ; un saut supérieur à 25 % doit rester cohérent pendant 1 s avant adoption. Au plus une mise à jour de vitesse toutes les 500 ms, avec un écart minimal de 3 pas `sx`. Aucun appel par battement. Solid ne reçoit pas de mises à jour de vitesse.

Si le tempo devient incertain, l'ancienne estimation est conservée 2 s au plus puis la vitesse revient à sa base sur 3 s. Une pause, un arrêt ou un changement de morceau invalident immédiatement l'ancien tempo : pas de maintien des 2 s, puis retour progressif. Les erreurs de détection moitié/double tempo restent possibles.

**Cela suit la rapidité globale de la musique, pas sa phase exacte.** Le nom de l'effet WLED « Bpm » ne signifie pas que Phoenix lui transmet directement un nombre de BPM : la livraison ajuste son paramètre `sx`. Elle n'envoie ni flash pour chaque kick, ni enveloppe de basses, ni variation de luminosité audio-réactive au ruban. Les animations audio-réactives de l'écran restent séparées.

## 7. Boutons, réglages manuels et panne réseau

- Le bouton Animation change les modes Phoenix/WLED lorsque `FOLLOW_THEME=true`.
- Le bouton Ruban et Power gardent la priorité : changer de morceau pendant l'extinction ou la veille ne doit rien rallumer.
- Une extinction manuelle dans WLED n'est pas annulée par un changement de morceau. En mode `power`, des couleurs peuvent encore être envoyées tant que l'alimentation est autorisée, mais sans commande d'allumage ; un prochain cycle volontaire Ruban/Power peut réactiver l'affichage.
- Un effet choisi manuellement dans WLED est détecté au contrôle périodique, environ toutes les 30 s pendant que le ruban est autorisé. L'application conserve cet effet ; les couleurs peuvent continuer à suivre l'écran. Pour un effet manuel non pris en charge, les mises à jour de vitesse cessent. Colorwaves, Chase 3 et Bpm peuvent encore suivre le tempo. Appuie sur Animation ou rallume le ruban pour redonner le choix du mode à l'application.
- Une couleur manuelle reste jusqu'au prochain changement de palette de l'écran. Un preset n'est jamais réécrit, mais son apparence active peut donc évoluer avec les couleurs de l'application.
- Pour tout contrôler manuellement, désactive l'intégration. Avec seulement `FOLLOW_THEME=false` et `FOLLOW_TEMPO=true`, couleurs et effet restent manuels ; la vitesse suit seulement un effet pris en charge, puis revient à la base du tableau, pas à l'ancienne vitesse manuelle.
- Une panne WLED ne doit pas bloquer Phoenix, l'audio ni Power. Les nouvelles tentatives sont espacées de 1, 2, 4, 8 puis 15 s maximum. Seul l'état le plus récent est renvoyé quand la communication redevient possible ; ce n'est pas une garantie de reconnexion en 15 s.

Pour simuler une panne, utilise si possible un blocage réseau temporaire limité au contrôleur dans la box. Ne coupe pas tout le Wi-Fi pendant AirPlay et ne débranche pas à chaud le 5 V du contrôleur pendant que le ruban reste alimenté. Ce test est facultatif si tu ne disposes pas d'un moyen sûr et réversible de l'isoler.

## 8. Diagnostic et validation sur le matériel

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.Ambience.status(), limit: :infinity, pretty: true)'
journalctl -u jukebox -n 150 --no-pager | grep -iE 'ambience|configuration error'
```

| Symptôme / état | Vérification |
| --- | --- |
| `disabled` | commutateur principal, `configuration`, `errors` |
| `manual` | les deux options de suivi sont désactivées |
| `suppressed` | lire `power.reason` : veille, ruban coupé, état matériel absent/périmé ou attente de l'état WLED |
| `pending` | commande en attente ; si persistant, lire l'erreur et l'état Power |
| `offline` | `last_error`, URL, Wi-Fi, isolation, puis `curl /json/info` |
| `segment_missing` | mauvais `JUKEBOX_WLED_SEGMENT_ID` ; ne recrée pas les segments au hasard |
| couleurs de secours permanentes | `palette.source` ; kiosk local chargé avec les nouveaux assets, pochette exploitable |
| effet fixe inattendu | `effect.note`, effet/palette indisponible sur ce firmware |
| le mode ne suit plus | `effect.manual_fx` ; sélection manuelle WLED, puis bouton Animation |
| vitesse fixe | `tempo.status` : `disabled`, `acquiring`, `static` ou `unsupported` ; regarder source, confiance, fraîcheur et mode |
| `sync: active`, mais `frames_stale?: true` | WLED est joignable ; enquêter sur l'analyse audio, pas sur le Wi-Fi WLED |

Pendant une musique rythmée, compare `tempo.raw_bpm`, `filtered_bpm`, `confidence`, `threshold`, `target_sx` et `applied_sx`. L'état de tempo peut passer par `following`, `holding` et `returning_to_baseline` ; `power_suppressed` est normal en veille. Ne baisse pas le seuil au hasard pour masquer l'absence de trames.

Si tu modifies volontairement les segments ou le firmware plus tard, relis les capacités sans écrire la configuration :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'Jukebox.Hardware.Ambience.refresh()'
```

Tests à effectuer dans cet ordre :

1. Couleurs de plusieurs pochettes, repli sans pochette, quatre modes, luminosité et presets inchangés.
2. Musiques lentes/moyennes/rapides ; pause et reprise ; pas de scintillement ni de coupure audio. Le mode `calm` reste fixe.
3. Ruban éteint → changement de morceau → toujours éteint ; rallumage → apparence courante.
4. Veille/reprise pendant la musique ; arrêt long ; aucun rallumage tardif.
5. Éventuelle panne WLED isolée et récupération, puis contrôle de `top` et `free -h` sur le Pi 2.

La commande WLED est locale et ne nécessite pas Internet. Cela ne garantit pas que YouTube Music puisse charger de nouveaux titres sans Internet.

## 9. Désactiver ou revenir en arrière

Pour arrêter immédiatement la synchronisation, sans redémarrage :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'Jukebox.Hardware.Ambience.set(:enabled, false)'
```

Cette commande est temporaire, perdue au redémarrage. Pour rendre l'arrêt permanent, mets `JUKEBOX_WLED_AMBIENCE_ENABLED=false` dans `/etc/jukebox/jukebox.env`, puis `sudo systemctl restart jukebox`. Le bouton Ruban et le contrôleur Power continuent de fonctionner selon leur configuration préalable. Les LEDs peuvent conserver leur dernier effet : désactiver la synchronisation ne signifie pas couper le ruban. Choisis ensuite un preset manuel ou utilise le bouton Ruban.

Pour désactiver seulement le tempo, mets `JUKEBOX_WLED_FOLLOW_TEMPO=false`, puis redémarre Phoenix : couleurs et modes restent synchronisés, aux vitesses de base. Aucune réinstallation n'est nécessaire. Pour un retour complet de release, utilise la sauvegarde et la procédure du document de mise à jour ; ne remets pas un vieux fichier env par-dessus des réglages plus récents sans comparaison.

---

# Phase 14 — Validation finale

## 0. Distinguer ce qui est prouvé de ce qui reste à tester

| Niveau de validation | État |
| --- | --- |
| Tests automatiques sur Mac avec entrées, GPIO, transport, Power et `xrandr` simulés | annoncés réussis par Fable, y compris installateur/rollback et release ; pas une preuve de compatibilité matérielle ARMv7 |
| Commandes manuelles `xrandr` à `0.7` puis `1.0` sur `HDMI-1` | validées par toi sur l'Acer |
| Application complète avec Xin-Mo, GPIO, DPMS et sortie réelle de `xrandr --verbose` | à valider sur le Pi avec les étapes ci-dessous |
| Récupération Wi-Fi | installée selon ton retour ; présence du timer et succès d'un contrôle sain à vérifier ; ne pas prétendre avoir validé toutes les pannes |
| Nouvelle synchronisation WLED (couleurs, modes, tempo, priorité à l'extinction) | tests simulés et navigateur sur Mac annoncés réussis par Fable ; tests réels Pi 2 / contrôleur à effectuer en Phase 13 bis |

Les sorties `xrandr --verbose` des tests de Fable étaient simulées. Si le parseur produit `malformed_reply`, conserve la vraie sortie du Pi pour Fable au lieu de modifier au hasard les seuils.

## 1. Vérifier les services

```bash
systemctl is-active avahi-daemon
systemctl is-active mosquitto
systemctl is-active shairport-sync
systemctl is-active jukebox
systemctl is-active jukebox-power-controller
curl --fail http://127.0.0.1:4000/ >/dev/null && echo 'Phoenix OK'
```

Si la récupération Wi-Fi est activée :

```bash
systemctl is-enabled jukebox-wifi-recover.timer
systemctl list-timers --all | grep jukebox-wifi
nmcli -f connection.autoconnect,connection.autoconnect-retries,802-11-wireless.powersave \
  connection show "netplan-wlan0-HENON-box"
```

Si le tap audio est activé :

```bash
aplay -L | grep -A1 '^jukebox_tap'
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.AudioAnalysis.NativeSource.status())'
```

## 2. Tester sans iPhone

- l'application apparaît automatiquement ;
- aucun bureau ni curseur ne reste visible ;
- l'écran ne s'éteint pas ;
- le Pi reste accessible en SSH ;
- `df -h /` montre plusieurs gigaoctets libres.

Laisse le jukebox inactif au-delà du délai qui provoquait auparavant l'extinction, puis vérifie `xset q` comme en Phase 9 : délais à zéro et DPMS activé. Un redémarrage Wi-Fi et une veille d'écran sont deux événements différents ; regarde aussi `uptime` si le kiosk a disparu puis est revenu.

## 3. Tester AirPlay

- `Jukebox` apparaît sur l'iPhone ;
- le son sort du bon DAC ;
- titre, artiste et album s'affichent ;
- la pochette apparaît ;
- la progression avance ;
- pause et reprise sont visibles ;
- l'interface revient en attente après la session ;
- les animations de volume et de basses suivent la musique ;
- les pulsations utilisent la détection lorsque sa confiance est suffisante ;
- une musique difficile à analyser revient proprement au tempo fixe.

## 4. Tester les commandes physiques

- morceau précédent ;
- Play/Pause ;
- morceau suivant ;
- boule disco + panneau ;
- ruban LED ;
- mode d'animation suivant ;
- luminosité de l'écran − ;
- luminosité de l'écran + ;
- aucun double déclenchement lors d'un appui.

Après déploiement de la livraison Fable, vérifie également :

```bash
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.status(), limit: :infinity, pretty: true)'
sudo -u jukebox cat /run/jukebox-power/state.json
```

- les codes correspondent au relevé `evtest`, pas à des indices de manette ;
- maintenir un bouton ne répète pas l'action ; deux fenêtres de l'application ne la doublent pas ;
- débrancher/rebrancher le Xin-Mo rétablit la connexion sans redémarrer Phoenix ;
- une commande de luminosité change l'image et le coefficient logiciel relu avec `xrandr --verbose` ;
- une indisponibilité de X11 ou un échec `xrandr` ne bloque ni les autres boutons ni le son ;
- modifier un code dans `jukebox.env` et redémarrer le service suffit à changer sa fonction.

Vérifie aussi le démarrage de Phoenix avant X11, le retour du coefficient après redémarrage de X11, et l'absence de coupures audio lors d'appuis répétés sur la luminosité. Les appuis rapprochés sont regroupés sur une fenêtre de 200 ms ; une seule commande `xrandr` est exécutée à la fois, avec lecture de confirmation tolérant un écart de `0.02`.

## 5. Tester la veille et l'arrêt complet

- appui court → écran, amplificateur et éclairages coupés ;
- nouvel appui court → retour de l'écran et des décors en quelques secondes ;
- réactivation différée de l'amplificateur sans bruit sourd ;
- appui maintenu trois secondes puis relâché → arrêt Linux propre ;
- pendant le `HALT`, ampli et éclairages restent coupés ;
- nouvel appui → démarrage complet ;
- démarrage automatique des services ;
- apparition du kiosk et réactivation différée de l'amplificateur.

Pendant la veille, appuie sur les huit boutons ordinaires : aucune action ne doit être appliquée ou rejouée au réveil. Le coefficient de luminosité précédent doit être conservé ou réappliqué sans retour imposé à `1.0`. Teste séparément un redémarrage complet de Phoenix : le coefficient revient alors à `JUKEBOX_BRIGHTNESS_DEFAULT`, conformément au choix de ne pas sauvegarder chaque appui sur la microSD.

Teste aussi, charges de puissance déconnectées, le bouton Power avec Phoenix arrêté (`sudo systemctl stop jukebox`), puis relance Phoenix (`sudo systemctl start jukebox`). Le contrôleur Power indépendant doit continuer à gérer la veille et l'arrêt propre. Un arrêt complet nécessite ensuite un démarrage complet, contrairement à la veille logicielle.

Pour tester son attente initiale, garde les charges déconnectées et le Wi-Fi sain, arrête Phoenix, puis redémarre uniquement `jukebox-power-controller`. Observe `status` : après 90 secondes au plus, `awake`, sorties demandées appliquées puis ampli 1,5 seconde plus tard. Termine en relançant Phoenix. Ne fais pas ce test en production avec des appareils alimentés : redémarrer le contrôleur réinitialise ses préférences. Vérifie également qu'une veille ou un arrêt pendant le délai de l'ampli annule réellement son allumage.

## 6. Surveiller les ressources pendant la musique

```bash
free -h
df -h /
top
```

Le système ne doit pas saturer continuellement la RAM, le swap ou le processeur.

---

# Diagnostic rapide

## `Jukebox` n'apparaît pas dans AirPlay

```bash
systemctl status shairport-sync --no-pager
systemctl status avahi-daemon --no-pager
avahi-browse -at
```

Vérifie :

- iPhone et Pi sur le même réseau local ;
- câble Ethernet actif ;
- absence de réseau invité ;
- isolation des clients désactivée sur la box.

## AirPlay apparaît mais aucun son ne sort

```bash
aplay -l
speaker-test -D plughw:CARD=Audio,DEV=0 -c 2 -r 44100 -F S16_LE -t sine -f 440 -l 1
journalctl -u shairport-sync -n 100 --no-pager
```

Baisse le volume de l'ampli avant ce test et arrête la session AirPlay pour libérer le DAC. Le test sinusoïdal ne dépend pas de la fréquence des fichiers WAV installés : il évite l'erreur « Sample rate doesn't match (48000) » avec une commande à 44100 Hz.

Si le DAC direct fonctionne mais pas `jukebox_tap`, exécute le script de retour arrière puis vérifie la Phase 10 :

```bash
sudo sh /home/jukebox/src/jukebox-app/ops/audio/rollback-audio-tap.sh
```

## Le son fonctionne mais l'écran ne se met pas à jour

```bash
shairport-sync -V
systemctl is-active mosquitto
mosquitto_sub -h 127.0.0.1 -v -t 'jukebox/shairport/#'
journalctl -u jukebox -n 100 --no-pager
```

Vérifie que Shairport et Phoenix utilisent exactement le même topic MQTT.

## Phoenix ne démarre pas

```bash
sudo systemctl status jukebox --no-pager
journalctl -u jukebox -n 150 --no-pager
sudo systemctl cat jukebox
```

Causes fréquentes :

- mauvais nom de release ;
- release compilée pour x86_64, ARM64 ou macOS au lieu d'ARMv7 ;
- `SECRET_KEY_BASE` manquant ;
- mauvais chemin `EnvironmentFile` au lieu de `/etc/jukebox/jukebox.env` ;
- variables différentes de celles de `runtime.exs` ;
- permissions incorrectes dans `/opt/jukebox`.

## Chromium est lent ou plante

```bash
free -h
ps -eo pid,comm,rss,%mem --sort=-rss | head -n 15
journalctl -b --no-pager | grep -iE 'chromium|oom|killed'
```

Réduis d'abord les effets visuels et la résolution. N'installe pas un bureau complet et ne lance pas d'autre navigateur.

## La carte de 16 Go se remplit

```bash
df -h /
sudo du -xhd1 /var /home/jukebox /opt 2>/dev/null | sort -h
sudo journalctl --disk-usage
```

Puis :

```bash
sudo apt clean
sudo journalctl --vacuum-size=100M
```

## Les boutons ne fonctionnent pas

```bash
lsusb
sudo evtest
id jukebox
```

Vérifie que le Xin-Mo apparaît, que chaque contact produit un code `EV_KEY` différent et que `jukebox` appartient au groupe `input`. Si `evtest` fonctionne mais pas l'application, contrôle :

- le chemin stable configuré dans `JUKEBOX_BUTTONS_DEVICE` et les huit codes numériques ;
- `JUKEBOX_BUTTONS_ENABLED=true` et l'absence de codes dupliqués ;
- le redémarrage de `jukebox.service` après modification des groupes/env ;
- le mode Power `awake` et la fraîcheur de `/run/jukebox-power/state.json` ;
- la présence du helper evdev dans la release, pas seulement dans le dossier source ;
- les éventuelles restrictions `PrivateDevices` / `DevicePolicy` de l'unité systemd. Ne supprime pas tout son durcissement : autorise seulement les périphériques nécessaires avec Fable.

```bash
journalctl -u jukebox -n 100 --no-pager
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.status(), limit: :infinity, pretty: true)'
```

La livraison de Fable ne comporte pas de lecteur Gamepad dans la page et ses raccourcis de développement sont exclus de la production. En cas de double action, vérifie surtout le mapping, le rebond et l'absence d'un second lecteur ajouté localement. Si le module diagnostic n'existe pas, la bonne release n'est pas déployée.

| Diagnostic | Vérification utile |
| --- | --- |
| `power.mode` différent de `awake` | boutons bloqués par conception ; consulter le contrôleur |
| `:missing`, `:stale` | contrôleur absent ou état de plus de 3 secondes ; ne pas fabriquer le fichier |
| `:unsafe_ownership`, `:unsafe_permissions` | fichier/répertoire non conformes ; rétablir l'installation root, pas un accès universel |
| `{:waiting, "enoent"}` | mauvais lien stable ou périphérique débranché |
| `{:waiting, "eacces"}` | utilisateur `jukebox` sans accès au périphérique |
| `{:helper_down, {:exited, 3}}` | paquet `python3-evdev` manquant |
| `buttons.missing_codes`, compteur `unassigned` | refaire le relevé avec `--diagnose` et corriger les codes |
| lumière « non confirmée » | résultat non observé dans les 2,5 secondes ; ne pas répéter automatiquement le toggle |

Le bouton Power se teste séparément entre GPIO3, broche 5, et GND, broche 6. Vérifie également :

```bash
systemctl status jukebox-power-controller --no-pager
journalctl -u jukebox-power-controller -n 100 --no-pager
grep -nE 'gpio-shutdown|i2c_arm' /boot/firmware/config.txt
systemctl status jukebox-led-power.service --no-pager
sudo -u jukebox /usr/local/sbin/jukebox-power-controller.py status
```

Aucune activation de `dtoverlay=gpio-shutdown` ni de `dtparam=i2c_arm=on` ne doit réserver GPIO3. L'ancien `jukebox-led-power.service` doit être absent ou désactivé/arrêté. Reprends la Phase 11 §1 si nécessaire ; l'installateur signale ces conflits sans les corriger.

## La luminosité de l'image ne change pas

1. Le Pi doit être éveillé, avec une session X11 active. Depuis SSH comme `jukebox`, refais les commandes ci-dessous.
2. Si `Can't open display` apparaît, vérifie la session `:0`, son utilisateur et l'existence de `/home/jukebox/.Xauthority`. N'utilise pas `xhost +` et ne désactive pas l'authentification X11.
3. Si `HDMI-1` est absent ou inactif, relève la sortie de `xrandr --query` avant de modifier `JUKEBOX_XRANDR_OUTPUT`. Ne confonds pas nom XRandR et nom du connecteur DRM.
4. Si le test manuel fonctionne mais pas les boutons, vérifie le backend `xrandr`, les trois variables de sortie/session X11, les codes `evtest`, les limites décimales et l'état Power. Le code décrit en Phase 12 doit avoir été livré et déployé.
5. Si seul le service échoue, contrôle son utilisateur et ses restrictions systemd : `ProtectHome` peut masquer `.Xauthority`, `PrivateTmp` peut masquer la socket X11. Fais adapter précisément l'accès nécessaire, sans retirer globalement les protections ni exécuter Phoenix en root.
6. Après un redémarrage complet, retrouver la valeur `JUKEBOX_BRIGHTNESS_DEFAULT` est normal. Si seul Chromium redémarre, la valeur en mémoire côté serveur doit rester inchangée.

Commandes de diagnostic, puis restauration de l'image normale :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xrandr --query
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  LC_ALL=C xrandr --verbose
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  xrandr --output HDMI-1 --brightness 0.7
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority \
  xrandr --output HDMI-1 --brightness 1.0
systemctl show jukebox -p User -p Group -p ProtectHome -p PrivateTmp
journalctl -u jukebox -n 100 --no-pager
```

Un backend actif peut réappliquer sa valeur demandée après un test manuel ; pour isoler ce test, mets temporairement `JUKEBOX_BRIGHTNESS_BACKEND=disabled` et redémarre Phoenix, puis restaure `xrandr` à la fin. Cela ne désactive pas les six autres actions. Le menu de luminosité de l'Acer n'est pas censé changer avec cette méthode. Aucun test DDC/CI ni modification de GPIO n'est requis.

Le statut `brightness.availability` distingue notamment `x11_unavailable`, `x11_unauthorized`, `xauthority_missing`, `xauthority_unreadable`, `output_missing`, `output_inactive`, `xrandr_missing`, `timeout` et `mismatch`. Pour `malformed_reply`, transmets à Fable la sortie réelle de `LC_ALL=C xrandr --verbose` exécutée avec les variables X11 ci-dessus. Le message `[brightness] X11 output "HDMI-1" ready` et `brightness.x11_ready? = true` confirment l'accès depuis le service, contrairement au seul test manuel.

## L'écran s'éteint tout seul ou le Pi redémarre

Pour une extinction après inactivité, reprends la Phase 9 §2 bis : `xset q`, mode Power et recherche d'un gestionnaire d'énergie concurrent. Ne désactive pas DPMS globalement et n'ajoute pas une boucle qui réveille l'écran, car elle empêcherait la veille manuelle.

Pour savoir s'il s'agissait plutôt d'un redémarrage automatique réseau :

```bash
uptime
journalctl -t jukebox-wifi -n 50 --no-pager
journalctl --list-boots --no-pager
systemctl list-timers --all | grep jukebox-wifi
```

Les interventions du timer, sa garde persistante et sa désactivation sont expliquées en Phase 1 bis. Ne supprime pas la garde pour provoquer de nouveaux redémarrages en boucle.

## L'écran ne sort pas de veille

Depuis SSH :

```bash
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset q | grep -A5 DPMS
DISPLAY=:0 XAUTHORITY=/home/jukebox/.Xauthority xset dpms force on
```

Vérifie que `.xinitrc` utilise bien `xset +dpms` et `xset dpms 0 0 0`, pas `xset -dpms`. Consulte également les logs du contrôleur pour un timeout `xset` ou une erreur d'accès à X11. Le réglage de luminosité `xrandr` validé ne garantit pas le fonctionnement de DPMS à travers HDMI–VGA. Si l'écran ignore encore les commandes, signale-le à Fable : **l'écran noir Phoenix n'est pas implémenté**, et n'est donc pas une solution disponible dans cette livraison.

## Le son fonctionne mais les animations ne réagissent pas

```bash
pgrep -af jukebox_audio_analyzer
journalctl -u shairport-sync -n 100 --no-pager | grep jukebox_audio
journalctl -u jukebox -n 100 --no-pager | grep audio
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.AudioAnalysis.NativeSource.status())'
```

- `received: 0` indique généralement un problème de socket ou de permissions ;
- des trames reçues sans réaction visuelle indiquent souvent le mode `calm`, un ancien JavaScript encore chargé ou un problème de hook ;
- plusieurs secondes de retard indiquent généralement l'absence de `buffer_size = 8820`.

## Les LEDs restent allumées après l'arrêt

- vérifie la résistance de rappel du module MOSFET ;
- vérifie que le module est actif à l'état haut ;
- vérifie que le contrôleur de sorties reçoit bien `SIGTERM` ;
- ne relie pas l'alimentation des LEDs aux broches 5 V du Pi.

Compare l'état publié par le contrôleur avec la tension réellement mesurée, sans manipuler les conducteurs sous tension. Un état logique `off` n'est pas une mesure électrique. Si la charge reste alimentée, débranche toutes les alimentations avant de vérifier les autres chemins d'alimentation/masse et la topologie du module.

## Le Pi affiche un éclair ou redémarre

Utilise une alimentation micro-USB 5 V stable avec un câble court. L'amplificateur et les LEDs doivent avoir leurs propres alimentations adaptées.

---

# Mise à jour de l'application

Pour la livraison WLED du 17 décembre 2026, utilise directement **`JUKEBOX_MISE_A_JOUR_WLED_FR.md`** : elle inclut transfert des assets, sauvegarde, protection des exécutables audio, activation en deux étapes et retour arrière. La procédure générale ci-dessous reste utile pour les autres mises à jour.

Pour une nouvelle version :

1. copie la source mise à jour ;
2. lance les tests et examine tout échec avant de continuer ;
3. construis les assets sur le Mac si Tailwind 4 est utilisé ;
4. reconstruis la release sur le Pi ARMv7 ;
5. conserve une copie de la release précédente ;
6. remplace `/opt/jukebox` ;
7. conserve les deux exécutables audio natifs grâce aux filtres de protection ; ne les reconstruis/réinstalle que si cette partie a réellement changé ;
8. vérifie que le helper des boutons est embarqué dans la release ;
9. redémarre Phoenix ;
10. vérifie les logs, l'écran, AirPlay, l'analyse audio et les commandes physiques.

Commence par les tests, séparément du remplacement de la release :

```bash
cd /home/jukebox/src/jukebox-app
MIX_ENV=test mix deps.get
MIX_ENV=test mix test
```

Sur le Pi 2, les tests sensibles aux délais peuvent échouer plus souvent que sur le Mac. Si cela arrive, conserve la sortie complète, le test concerné et la seed, puis transmets-les à Fable. **Ne poursuis pas le déploiement sur la seule hypothèse que « c'est le Pi qui est lent »** ; une erreur de compilation ou une assertion fonctionnelle doit aussi être diagnostiquée. La release actuellement en service peut rester en place pendant cette analyse.

Après validation des tests et construction/transfert des assets selon la Phase 7 :

```bash
df -h /
du -sh /opt/jukebox
```

Vérifie qu'il reste assez d'espace pour la compilation et une copie de la release ; la microSD ne fait que 16 Go. Puis, sans arrêter la version actuelle :

```bash
(
  set -e
  cd /home/jukebox/src/jukebox-app
  MIX_ENV=prod mix deps.get --only prod
  MIX_ENV=prod mix compile
  MIX_ENV=prod mix release --overwrite
  test -x _build/prod/rel/jukebox/bin/jukebox
)
```

Ne poursuis pas après une erreur. Sauvegarde avant toute édition de l'env :

```bash
(
  set -e
  jukebox_backup_dir=$(sudo mktemp -d /opt/jukebox-backup.XXXXXXXX)
  sudo cp -a /opt/jukebox "$jukebox_backup_dir/release"
  sudo install -m 600 /etc/jukebox/jukebox.env "$jukebox_backup_dir/jukebox.env"
  printf 'Sauvegarde à conserver : %s\n' "$jukebox_backup_dir"
)
```

Note le chemin affiché. Le dossier privé protège les secrets de l'env. Après sauvegarde réussie, mets la musique en pause et applique :

```bash
(
  set -e
  cd /home/jukebox/src/jukebox-app
  test -x _build/prod/rel/jukebox/bin/jukebox
  sudo systemctl stop jukebox
  sudo rsync -a --delete \
    --filter='P /bin/jukebox_audio_tap' \
    --filter='P /bin/jukebox_audio_analyzer' \
    _build/prod/rel/jukebox/ /opt/jukebox/
  sudo chown -R jukebox:jukebox /opt/jukebox
  sudo systemctl start jukebox
)
sudo systemctl status jukebox --no-pager
```

`rsync --delete` ne doit viser que `/opt/jukebox/` : il retire les fichiers absents de la nouvelle release, sauf les deux binaires natifs protégés contre la suppression. Ne change pas sa destination pour `/opt` ou `/home`. Une erreur après l'arrêt de Phoenix impose de vérifier la copie ou de restaurer la sauvegarde avant de relancer une release partielle. Recharge le kiosk une fois (`Ctrl+R`) pour qu'il charge les nouveaux assets ; ne lance pas un second Chromium.

**Si le code natif audio a lui aussi changé**, lis la procédure du dépôt, compile et teste ses nouveaux binaires avant de remplacer ceux installés ; son installation se fait avec la cible `make ... install` validée dans le dépôt. Prévois une interruption de la lecture et le redémarrage nécessaire du processus qui utilise ces binaires. Les filtres ci-dessus ne les mettent pas à jour à eux seuls si la release ne les contient pas. Ce cas ne concerne pas la livraison WLED seule. Ne relance pas automatiquement `install-audio-tap.sh`, car ta configuration ALSA/DAC est déjà adaptée.

Adapte toujours le nom `jukebox` au vrai nom de la release.

Le lecteur evdev doit être embarqué sous le répertoire `priv` de l'application dans la release. Le contrôleur Power, lui, reste installé en dehors de la release sous `/usr/local/sbin`, avec ses fichiers possédés par root. Ne l'écrase pas par une copie récursive appartenant à `jukebox`. Si le contrôleur a changé, applique séparément `sudo sh ops/hardware/install-power-controller.sh --restart` depuis le répertoire source, comme en Phase 12, puis vérifie `state.json`, les logs et les transitions Power. Une copie des nouveaux fichiers sans redémarrage ne met pas à jour le processus actif.

Pour revenir en arrière, arrête Phoenix et restaure uniquement le contenu du sous-dossier `release/` de la sauvegarde choisie vers `/opt/jukebox/`, puis relance-le et recharge le kiosk. Le document WLED donne le bloc exact avec vérification du chemin. Si le contrôleur Power a aussi été modifié, utilise séparément `--rollback` suivant la Phase 11 §4 et la documentation du dépôt : restaurer la release ne restaure pas ce script ni son unité. Un ancien contrôleur sans publication d'état ne convient pas à la nouvelle intégration des boutons. Ne restaure pas tout le fichier env si cela écraserait des réglages plus récents ; compare la copie et ne remets que les valeurs nécessaires.

Après plusieurs déploiements validés, supprime manuellement les anciennes copies devenues inutiles afin de préserver l'espace de la microSD.

---

# Sources techniques principales

- Raspberry Pi 2 Model B : https://www.raspberrypi.com/products/raspberry-pi-2-model-b/
- Images Raspberry Pi OS et espace requis : https://www.raspberrypi.com/software/operating-systems/
- Premier démarrage Raspberry Pi : https://www.raspberrypi.com/documentation/computers/getting-started.html
- Compilation Shairport Sync : https://github.com/mikebrady/shairport-sync/blob/master/BUILD.md
- AirPlay 2 et configuration minimale : https://github.com/mikebrady/shairport-sync/blob/master/AIRPLAY2.md
- MQTT et commandes Shairport : https://github.com/mikebrady/shairport-sync/blob/master/MQTT.md
- Exemple complet de configuration : https://github.com/mikebrady/shairport-sync/blob/master/scripts/shairport-sync.conf
- Plugins PCM ALSA, notamment le plugin `file` : https://www.alsa-project.org/alsa-doc/alsa-lib/pcm_plugins.html
- Bibliothèque d'analyse musicale aubio : https://aubio.org/
- API JSON WLED : https://kno.wled.ge/interfaces/json-api/
- Releases Phoenix : https://hexdocs.pm/phoenix/releases.html
- Installation Elixir : https://elixir-lang.org/install.html
- Overlays `gpio-shutdown` et `gpio-poweroff` : https://github.com/raspberrypi/firmware/blob/master/boot/overlays/README
- Manuel xrandr, notamment `--brightness` (réglage logiciel de la rampe gamma) : https://manpages.debian.org/testing/x11-xserver-utils/xrandr.1.en.html
- Événements d'entrée Linux : https://docs.kernel.org/input/event-codes.html
- Lecteur Python evdev : https://python-evdev.readthedocs.io/en/stable/tutorial.html
- Documentation de livraison Fable : `docs/physical-controls.md`, copie complète fournie dans cette conversation (référence pour les commandes, variables, états et tests de l'application).
- Documentation d'implémentation Fable : « LED strip following the screen (WLED) », fournie dans `Texte collé(3).txt` ; référence pour la Phase 13 bis et la procédure WLED dédiée. Ce texte décrit le code livré ; il ne constitue pas un test sur le matériel du jukebox.
- rsync, filtres de protection côté destination : https://rsync.samba.org/ftp/rsync/rsync.1.html
- X.Org, `xset` et délais DPMS : https://xorg.freedesktop.org/archive/X11R7.5/doc/man/man1/xset.1.html
- NetworkManager, autoconnect et retries : https://networkmanager.dev/docs/api/latest/settings-connection.html
- NetworkManager, économie d'énergie Wi-Fi : https://networkmanager.dev/docs/api/latest/settings-802-11-wireless.html
- Délais des timers systemd : https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html
- Spécifications du module DFRobot DFR0457 (à compléter par le schéma exact avant câblage de puissance) : https://wiki.dfrobot.com/dfr0457/
