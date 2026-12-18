# Quota Display

Vos quotas Codex, Claude, Gemini et Grok en un coup d’œil : dans la barre de
menus du Mac, dans Chrome ou sur un mini-écran tactile LILYGO T-Display S3 Long.

![Page 1 du tableau de bord : quotas Codex et Claude sur 5 heures et sur la semaine, resets en banque, quota Fable et crédits API](docs/assets/dashboard-page-1.png)

![Page 2 du tableau de bord : quotas Gemini sur 5 heures et sur la semaine, limites Grok](docs/assets/dashboard-page-2.png)

Les deux pages du Companion macOS 1.1.24, avec des données de démonstration. La
flèche sous les cartes passe de l’une à l’autre.

## Télécharger

| Pour | Version | |
| --- | --- | --- |
| Mac | Companion 1.1.24 | [Télécharger](https://github.com/pducharme/codex-claude-quota-display/releases/tag/v1.1.24) · [Guide](docs/companion-mac.md) |
| Mini-écran | Firmware 2026.12.18 | [Télécharger](https://github.com/pducharme/codex-claude-quota-display/releases/tag/firmware-2026.12.18) · [Guide](docs/mini-ecran.md) |
| Chrome | Extension 1.0.4 | [Télécharger](https://github.com/pducharme/codex-claude-quota-display/releases/tag/chrome-v1.0.4) · [Guide](docs/extension-chrome.md) |

Commencez par le Mac : c’est lui qui lit les quotas et les sert au mini-écran, à
Chrome et aux autres Mac.

## Ce qui est affiché

- **Codex et Claude** : quotas restants sur 5 heures et sur la semaine, forfait,
  quota Fable et resets en banque avec leurs dates.
- **Crédits** : crédits OpenAI Work/Codex, crédits API mensuels OpenAI et Claude
  (utilisé / accordé en USD, expiration) et crédits API Claude achetés.
- **Gemini et Grok** sur la deuxième page du Companion. Sur les mini-écrans et
  dans Chrome, cette page est en préparation.
- **Rythme** : sous chaque jauge, des segments indiquent où la consommation
  devrait en être dans la période.
- **Sur le Mac** : pourcentage restant dans la barre de menus, fenêtre
  permanente, mode toujours au premier plan, choix des fournisseurs affichés.
- **Sur le mini-écran** : détail au toucher, météo sur cinq jours, veille
  programmée et pages sur mesure avec le Designer.

Tout s’actualise automatiquement toutes les cinq minutes.

## Installer le Companion macOS

Il faut macOS 13 ou plus récent, Python 3.9 ou plus récent, et Codex.app ou
Claude Desktop connectés.

1. Téléchargez le
   [paquet 1.1.24](https://github.com/pducharme/codex-claude-quota-display/releases/download/v1.1.24/Quota-Display-1.1.24.pkg)
   et ouvrez-le. Si macOS le bloque, utilisez **clic droit → Ouvrir**.
2. Ouvrez **Quota Display** dans la barre de menus.
3. Dans **Paramètres → API et connexions → Connexions**, autorisez Claude
   Desktop, puis connectez au besoin Gemini, OpenAI Platform et Claude Console.

Les mises à jour arrivent ensuite par **Paramètres → Mises à jour**.
Le [guide du Companion](docs/companion-mac.md) détaille les connexions, les
crédits, la barre de menus et le partage d’une source entre plusieurs Mac.

## Installer le mini-écran

![Aperçu du mini-écran : quotas et crédits Codex et Claude, puis le noir pendant la veille](docs/assets/mini-screen-sleep.gif)

Matériel pris en charge : **LILYGO T-Display S3 Long**. Le firmware s’installe
par USB.

- **Avec un agent IA** (Codex, Claude Code, Qwen Code…) : ouvrez ce dépôt et
  demandez-lui de suivre [AGENTS.md](AGENTS.md).
- **À la main** : suivez le [guide du mini-écran](docs/mini-ecran.md).

Au premier démarrage, l’écran crée un Wi-Fi `QuotaDisplay-XXXXXX`.
Connectez-vous-y, ouvrez `http://192.168.4.1`, puis saisissez votre Wi-Fi ainsi
que l’adresse et le jeton donnés par **Copier la configuration API** dans le
Companion.

Le guide couvre aussi les gestes, la veille nocturne et le Designer, qui a son
[propre guide en ligne](https://pducharme.github.io/codex-claude-quota-display/).

## Installer l’extension Chrome

L’extension affiche dans Chrome le tableau de bord du Mac source, qui doit rester
allumé.

1. Téléchargez le ZIP de la
   [version 1.0.4](https://github.com/pducharme/codex-claude-quota-display/releases/tag/chrome-v1.0.4)
   et décompressez-le.
2. Dans `chrome://extensions`, activez le **Mode développeur**, puis choisissez
   **Charger l’extension non empaquetée**.
3. Dans l’extension, collez la configuration obtenue avec **Copier la
   configuration API** dans le Companion.

[Guide de l’extension](docs/extension-chrome.md) ·
[Confidentialité de l’extension](chrome-extension/PRIVACY.md)

## Confidentialité et réseau

- Les sessions de vos comptes restent sur le Mac source. Seuls les quotas, les
  soldes de crédits, les heures de remise à zéro et la météo sont transmis aux
  autres appareils.
- Le pont API utilise HTTP sur le port `8788`. Gardez-le sur un réseau de
  confiance ou un VPN, sans l’exposer sur Internet.
- Le Companion signale ses échecs d’actualisation à GlitchTip, sans jeton,
  compte ni quota. Pour l’arrêter, décochez **Paramètres → Partager les erreurs
  techniques**. [Ce qui est envoyé](docs/companion-mac.md#diagnostic-des-actualisations).

## Pour aller plus loin

- [Architecture, API locale et développement](docs/developpement.md)
- [Notices des composants tiers](THIRD_PARTY_NOTICES.md)
- [Dépôt matériel LilyGO](https://github.com/Xinyuan-LilyGO/T-Display-S3-Long)
  et [documentation Open-Meteo](https://open-meteo.com/en/docs)

## Avis

Quota Display est un projet indépendant, sans affiliation avec OpenAI,
Anthropic, Google, xAI ou LILYGO. Les noms et marques appartiennent à leurs
propriétaires respectifs. Les intégrations reposent sur les sessions locales des
applications et peuvent nécessiter une adaptation si leurs interfaces changent.
