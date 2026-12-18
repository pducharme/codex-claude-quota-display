# Architecture, API locale et développement

[← Retour à l’accueil](../README.md)

## Architecture

Un Mac agit comme source et garde les sessions des fournisseurs localement. Son
pont API transmet uniquement les quotas, les soldes de crédits, les heures de remise à zéro et les
données météo aux autres appareils :

```text
Codex.app + Claude Desktop
            │
       Companion source
            │ API locale :8788
            ├── mini-écran ESP32
            ├── autres Companions macOS
            └── extension Chrome
```

Le projet contient quatre parties :

- `bridge/quota_menu.swift` : Companion macOS natif;
- `bridge/quota_bridge.py` : pont API local;
- `firmware/` : firmware PlatformIO du T-Display S3 Long;
- `chrome-extension/` : Companion Chrome, client de l’API du Mac source.

## API locale

Le pont écoute par défaut sur le port `8788` et actualise les fournisseurs
toutes les cinq minutes.

| Méthode | Endpoint | Authentification | Rôle |
| --- | --- | --- | --- |
| `GET` | `/health` | Non | État du pont |
| `GET` | `/v1/quotas` | Jeton Bearer | Quotas et état des fournisseurs |
| `GET` | `/v1/weather?city=<ville>` | Jeton Bearer | Conditions et prévisions météo |
| `POST` | `/v1/refresh` | Jeton Bearer | Nouvelle lecture des fournisseurs |
| `POST` | `/v1/display` | Jeton Bearer | Fournisseurs visibles et horaire de veille des mini-écrans |

L’adresse et le jeton se copient depuis **Copier la configuration API** dans le
Companion.

Le pont utilise HTTP sur le réseau local. Ne redirigez pas le port `8788` vers
Internet; utilisez un réseau de confiance ou un VPN. Les jetons OpenAI et
Anthropic ne sont jamais envoyés aux écrans ni aux Companions clients.

## Développement

L’installation depuis les sources nécessite les outils de ligne de commande
Xcode :

```sh
cd bridge
./install.sh
```

Vérifications principales :

```sh
python3 bridge/test_quota_bridge.py
python3 bridge/test_installer.py
python3 firmware/test_status_led.py
c++ -std=c++11 -Wall -Wextra -pedantic firmware/test_configuration.cpp -o /tmp/quota-configuration-test
/tmp/quota-configuration-test
c++ -std=c++11 -Wall -Wextra -pedantic firmware/test_sleep.cpp -o /tmp/quota-sleep-test
/tmp/quota-sleep-test
python3 bridge/quota_bridge.py --once
```

Pour construire une Release, créez d’abord
`release-notes/<version>.html`, puis lancez :

```sh
bridge/build_pkg.sh 1.2.3
bridge/generate_appcast.sh 1.2.3
```

Le script de construction compile le Companion pour `arm64` et `x86_64`,
valide sa signature et exécute son autotest natif. La clé privée correspondant
à `bridge/QuotaDisplay-Signing.cer` doit être présente dans le trousseau du
responsable des releases. Le certificat public est versionné; la clé privée
reste dans le trousseau et ne doit pas être remplacée à chaque version.

La signature Apple Developer ID stabilise les autorisations du trousseau. Le test
`python3 bridge/test_signing.py` vérifie qu’une deuxième version conserve
l’accès à un élément synthétique et qu’un binaire non autorisé reste refusé.
