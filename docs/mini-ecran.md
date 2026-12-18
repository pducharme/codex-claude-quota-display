# Mini-écran

[← Retour à l’accueil](../README.md)

## Installer le mini-écran

Matériel pris en charge : **LILYGO T-Display S3 Long**, écran 180×640 utilisé en
mode paysage. Le firmware prend en charge le contrôleur tactile CST3530 des
révisions actuelles.

Avec un agent IA (Codex, Claude Code, Qwen Code…) : ouvrez ce dépôt et
demandez-lui de suivre [AGENTS.md](../AGENTS.md) pour installer ou mettre à jour
votre écran.

### Firmware précompilé

Téléchargez `quota-display-power-2026.12.18-app.bin` et sa somme SHA-256 dans la
[release firmware du 18 décembre 2026](https://github.com/pducharme/codex-claude-quota-display/releases/tag/firmware-2026.12.18).
Sur un écran déjà configuré, écrivez cette image application à **`0x10000`**
pour conserver les réglages. Cette version corrige les coupures d’alimentation
d’un écran sans batterie branché sur un câble ou un port USB un peu faible :
sans batterie, la charge est arrêtée; avec une batterie, elle reste active.
Pour les crédits API mensuels OpenAI, le Companion source doit utiliser la version 1.1.17
ou une version plus récente et être connecté à OpenAI Platform. L’affichage
hebdomadaire adaptatif, les crédits Claude, le Designer et les alertes Avion
restent pris en charge.

La [version firmware du 20 septembre 2026](https://github.com/pducharme/codex-claude-quota-display/releases/tag/firmware-2026.09.20)
inclut les réglages web tactiles et désactive la DEL de charge clignotante dès
le démarrage, y compris pendant la veille. La charge de la batterie reste active.
Les deux images et leurs sommes SHA-256 sont disponibles dans cette release,
indépendamment des mises à jour de l’application Mac.

Pour une première installation, téléchargez cette
[image complète `quota-display-power-2026.12.18-full.bin`](https://github.com/pducharme/codex-claude-quota-display/releases/download/firmware-2026.12.18/quota-display-power-2026.12.18-full.bin)
et écrivez-la à l’adresse `0x0` depuis le dossier de téléchargement :

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install esptool
SERIAL_PORT=/dev/cu.usbmodemXXXX
python -m esptool --chip esp32s3 --port "$SERIAL_PORT" \
  write_flash 0x0 quota-display-power-2026.12.18-full.bin
```

Remplacez la valeur de `SERIAL_PORT` par le port USB détecté sur votre
ordinateur.

Pour **mettre à jour un écran déjà configuré**, utilisez uniquement l’image
application à `0x10000` afin de conserver le Wi-Fi, la clé et l’horaire de veille :

```sh
python -m esptool --chip esp32s3 --port "$SERIAL_PORT" \
  write_flash 0x10000 quota-display-power-2026.12.18-app.bin
```

N’utilisez pas l’image complète à `0x0` pour cette mise à jour : elle recouvre
aussi la zone des réglages.

### Compilation depuis les sources

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install platformio
SERIAL_PORT=/dev/cu.usbmodemXXXX
cd firmware
pio run
pio run --target upload --upload-port "$SERIAL_PORT"
```

### Configuration Wi-Fi

Au premier démarrage, l’écran crée un réseau nommé `QuotaDisplay-XXXXXX`. Le
mot de passe temporaire est affiché sur le LCD.

1. Connectez un téléphone ou un ordinateur à ce réseau.
2. Ouvrez `http://192.168.4.1`.
3. Saisissez le Wi-Fi local, l’adresse du Companion source, le jeton API et la
   ville utilisée pour la météo.
4. Enregistrez. L’écran redémarre et commence sa synchronisation.

### Modifier l’adresse de l’API ou sa clé

Aucun accès aux boutons du boîtier n’est nécessaire :

1. Maintenez le doigt **deux secondes sur l’écran tactile**, même pendant la veille.
2. L’écran affiche son adresse web et un code temporaire.
3. Depuis un téléphone ou un ordinateur sur le **même Wi-Fi**, ouvrez cette
   adresse. Connectez-vous avec **admin** et le code affiché sur l’écran.
4. Modifiez **Adresse de l’API** et/ou **Clé API**, puis choisissez
   **Enregistrer et redémarrer**.

Le Wi-Fi et la ville restent configurés. Laissez la clé vide pour conserver
la clé actuelle; elle n’est jamais renvoyée dans la page. La section **Wi-Fi et
météo** permet aussi de modifier ces réglages. Un mot de passe Wi-Fi vide
conserve celui du même réseau, sauf si **Ce réseau Wi-Fi n’a pas de mot de passe**
est coché.

L’accès expire après cinq minutes ou lorsque vous touchez à nouveau l’écran.
Les quotas sont en pause pendant l’affichage du code. Le code ne dépend pas de
l’ancienne clé API : vous pouvez donc remplacer une clé devenue invalide.
La page utilise HTTP et doit rester sur un réseau de confiance.

Cette fonction nécessite une première mise à jour du firmware par USB sur
chaque écran déjà installé; ensuite, les réglages se modifient par le Web.
Si le Wi-Fi est inaccessible au démarrage, le réseau `QuotaDisplay-XXXXXX`
s’ouvre automatiquement et conserve les réglages pour les corriger. Le maintien
de **BOOT** pendant trois secondes au démarrage reste un accès de secours au
portail, sans effacement préalable.

## Utilisation du mini-écran

- Touchez la carte Codex ou Claude pour consulter les resets en banque et leur expiration.
  Le Companion offre la même vue au clic. Les resets Claude sont lus depuis le
  compte Claude Desktop autorisé sur le Mac source; une lecture indisponible
  affiche `—`, jamais un faux zéro. Cette vue ne consomme aucun reset.
- Glissez vers la gauche pour afficher la météo; glissez vers la droite pour
  revenir aux quotas.
- Tirez brièvement depuis le bord supérieur pour forcer une actualisation
  Codex et Claude sur la source.
- Un point vert indique une lecture valide, orange une dernière valeur conservée
  et rouge une source indisponible.
- Lorsqu’un fournisseur est masqué ou indisponible, l’autre occupe
  automatiquement toute la largeur, sans reflash.
- Lorsqu’une limite 5 h n’est pas fournie, sa section disparaît et la semaine
  occupe toute la largeur de la carte. Une valeur fournie à 0 % reste affichée.
- `NON FOURNI` signifie que le fournisseur n’a pas retourné cette fenêtre de
  quota; l’application n’invente alors aucune valeur.
- Relance préventive du LCD toutes les 30 minutes pour récupérer un écran noir
  sans débrancher l’ESP32.

## Veille des mini-écrans

Dans **Paramètres → Mini-écrans → Veille des mini-écrans…**, activez la veille puis choisissez
l’heure d’extinction et de réveil (23:00–07:00 proposé). Elle est désactivée
par défaut et s’applique à tous les mini-écrans liés à la source sélectionnée.
Les heures suivent le fuseau indiqué dans la fenêtre, y compris les changements
d’heure. Les deux heures doivent être différentes.

Le Companion source et le firmware des écrans doivent être mis à jour une
première fois. Ensuite, les changements d’horaire arrivent par la synchronisation
habituelle, sans reflash. Chaque écran conserve l’horaire en mémoire et l’exécute
même si le Mac dort ou si la source est temporairement indisponible.

Pendant la veille, le rétroéclairage est éteint, le LCD est au repos et les
animations, gestes et relances préventives du LCD sont suspendus. La connexion
reste active pour recevoir les modifications. Le réveil est automatique; pour
réveiller les écrans plus tôt, désactivez la veille dans le Companion.
Après une coupure d’alimentation, l’écran attend une heure valide fournie par
la source ou par NTP avant d’appliquer l’horaire.

## Designer

**Paramètres → Mini-écrans → Designer…** ouvre l'éditeur de pages : six polices,
modèles Quotas/Météo/Horloge/Focus, composition libre et suivi des avions à
proximité avec bascule automatique. Une première mise à jour du firmware est
requise; les publications de pages suivantes passent par HTTP. La version 1.1.8
ajoute une page Avion animée et une durée d’alerte réglable, de 0,1 seconde à
24 heures, avec 3 secondes par défaut. Après installation du firmware associé,
ce réglage se transmet par Wi-Fi, sans nouveau flash.

Consultez le [guide du Designer et son état de validation](designer-v1.md).
Le firmware de la [release 1.1.8](https://github.com/pducharme/codex-claude-quota-display/releases/tag/v1.1.8)
a été installé sur un écran de référence, avec tactile, connexion et composition
confirmés. La validation du deuxième écran et des intégrations avec les comptes
réels reste distincte. Le rendu spécial Avion est intégré au firmware.
