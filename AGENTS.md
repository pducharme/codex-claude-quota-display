# Instructions pour agents IA

Ce fichier s’adresse à un agent IA (Codex, Claude Code, Qwen Code ou autre) à qui
une personne demande d’installer ou de mettre à jour le firmware de son
mini-écran Quota Display. Suis les étapes dans l’ordre. Le reste du projet est
décrit dans [README.md](README.md) et le [guide du mini-écran](docs/mini-ecran.md).

## À savoir avant de commencer

- Matériel pris en charge : **LILYGO T-Display S3 Long** (ESP32-S3), rien d’autre.
- Le firmware s’installe par USB seulement. Il n’existe pas de mise à jour par Wi-Fi.
- Utilise les images précompilées des versions GitHub. Ne compile depuis les
  sources que si la personne le demande.
- Il y a deux images et deux adresses. Les confondre efface les réglages.

| Situation | Image | Adresse | Réglages de l’écran |
| --- | --- | --- | --- |
| Écran déjà configuré | `…-app.bin` | `0x10000` | Wi-Fi, clé API, Designer et veille conservés |
| Première installation, ou remise à neuf demandée | `…-full.bin` | `0x0` | Effacés |

- N’utilise jamais `erase_flash` pour une mise à jour.
- Ne lis pas la zone des réglages de l’écran (`0x9000`) : elle contient le mot
  de passe Wi-Fi et la clé API. N’affiche et ne demande jamais le jeton du
  Companion dans la conversation.
- Avant d’écrire, annonce l’image et l’adresse choisies et attends l’accord de
  la personne.

## 1. Demander la situation

Demande si l’écran est **déjà configuré** (il affiche des quotas ou l’a déjà
fait) ou si c’est une **première installation**. Dans le doute, traite-le comme
déjà configuré : l’image application ne détruit rien.

## 2. Installer esptool

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install esptool
```

Sous Windows : `py -m venv .venv` puis `.venv\Scripts\activate`.

## 3. Trouver le port USB

Branche l’écran avec un câble USB-C de données, de préférence sans
concentrateur.

- macOS : `ls /dev/cu.usbmodem*`
- Linux : `ls /dev/ttyACM*`
- Windows : un port `COMx` dans le Gestionnaire de périphériques

Un seul programme peut utiliser le port : ferme tout moniteur série avant de
flasher.

Si aucun port n’apparaît, ou si l’écran redémarre en boucle, essaie un autre
câble et un autre port USB, puis passe en **mode téléchargement** : maintiens
**BOOT**, appuie sur **RST**, relâche **RST**, puis relâche **BOOT**.

## 4. Télécharger la dernière version du firmware

Les versions du firmware portent une étiquette `firmware-AAAA.MM.JJ`. La version
marquée « Latest » sur GitHub est l’application Mac, pas le firmware. Ignore les
brouillons et les préversions.

```sh
REPO=pducharme/codex-claude-quota-display
TAG=$(gh release list --repo "$REPO" --exclude-drafts --exclude-pre-releases --limit 50 \
  --json tagName -q '[.[].tagName | select(startswith("firmware-"))][0]')
gh release download "$TAG" --repo "$REPO" --dir firmware-dl
```

Sans `gh` : interroge `https://api.github.com/repos/pducharme/codex-claude-quota-display/releases`,
prends la première entrée dont `tag_name` commence par `firmware-` avec `draft`
et `prerelease` à `false`, et télécharge ses trois fichiers
(`browser_download_url`).

Vérifie ensuite les empreintes. Arrête-toi si une ligne échoue.

```sh
cd firmware-dl && shasum -a 256 -c SHA256SUMS && cd ..
```

Sous Linux, remplace `shasum -a 256` par `sha256sum`.

## 5. Écrire l’image

Écran déjà configuré :

```sh
python -m esptool --chip esp32s3 --port "$PORT" write_flash 0x10000 firmware-dl/*-app.bin
```

Première installation :

```sh
python -m esptool --chip esp32s3 --port "$PORT" write_flash 0x0 firmware-dl/*-full.bin
```

`$PORT` est le port trouvé à l’étape 3. Si l’écriture a été faite en mode
téléchargement, appuie sur **RST** pour redémarrer l’écran.

Facultatif, avant une mise à jour : garder une copie de l’application en place
pour pouvoir y revenir. La lecture prend plusieurs minutes et ne contient aucun
réglage.

```sh
python -m esptool --chip esp32s3 --port "$PORT" read_flash 0x10000 0x300000 sauvegarde-app.bin
```

## 6. Vérifier le démarrage

L’écran doit s’allumer en quelques secondes. Pour lire son journal :

```sh
python -m serial.tools.miniterm "$PORT" 115200
```

Lignes attendues : `Charge status LED: disabled`, `Charger without battery: set`,
puis `Wi-Fi connected: <adresse>` et `Quota data refreshed: …` sur un écran
configuré. Les toutes premières lignes peuvent manquer, car le port USB
réapparaît après le démarrage. Signale à la personne toute ligne `I2C error`.

## 7. Première installation : configurer l’écran

1. L’écran crée un réseau Wi-Fi `QuotaDisplay-XXXXXX` et affiche son mot de passe.
2. La personne s’y connecte et ouvre `http://192.168.4.1`.
3. Elle saisit son Wi-Fi, l’adresse du Companion source, le jeton API et la ville
   de la météo. L’adresse et le jeton se copient depuis **Copier la configuration
   API** dans le Companion.
4. Elle enregistre. L’écran redémarre et se synchronise.

C’est la personne qui saisit le mot de passe Wi-Fi et le jeton, pas toi. Sans
Companion installé, renvoie-la à la section « Installer le Companion macOS » du
README.

## 8. Rendre compte

Indique la version installée (l’étiquette), l’image et l’adresse utilisées, le
résultat du contrôle des empreintes et ce que tu as observé au démarrage. Dis
aussi ce que tu n’as pas pu vérifier.

## En cas de problème

- **Image complète écrite sur un écran configuré** : les réglages sont perdus.
  Reprends à l’étape 7.
- **Revenir à une version précédente** : même procédure avec l’image
  `…-app.bin` d’une étiquette plus ancienne, à `0x10000`.
- **Modifier l’adresse ou la clé API sans reflasher** : maintenir le doigt deux
  secondes sur l’écran, puis suivre la section « Modifier l’adresse de l’API ou
  sa clé » du [guide du mini-écran](docs/mini-ecran.md).
