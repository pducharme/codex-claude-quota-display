# Companion macOS

[← Retour à l’accueil](../README.md)

## Installer le Companion macOS

### Prérequis

- macOS 13 ou une version plus récente;
- Python 3.9 ou plus récent (Python.org, Homebrew ou outils de ligne de commande Apple);
- Codex.app et/ou Claude Desktop installés et connectés.

Pour mettre à jour un Companion déjà installé, utilisez **Paramètres → Mises à
jour → Vérifier les mises à jour…**. Le ZIP contient l’application universelle signée Developer ID, distribuée avec Sparkle.
Les versions antérieures à 1.0.7 restent dirigées vers une installation manuelle
depuis la page de téléchargement.

Pour une première installation avec configuration du pont API, téléchargez le
[paquet 1.1.24](https://github.com/pducharme/codex-claude-quota-display/releases/download/v1.1.24/Quota-Display-1.1.24.pkg),
puis ouvrez-le. Le paquet universel prend en charge Apple Silicon et Intel. Il
installe le Companion et son pont API, puis configure leur démarrage à
l’ouverture de session.

Le paquet n’est pas encore notarié par Apple.
Si macOS le bloque, utilisez **clic droit → Ouvrir** ou autorisez-le dans
**Réglages Système → Confidentialité et sécurité**.

Le paquet vérifie Python avant de modifier l’installation. Si les outils de
ligne de commande Apple sont encore en cours d’installation, attendez la fin,
puis rouvrez le paquet. Leur installation se lance avec `xcode-select --install`.

Après l’installation :

1. Ouvrez **Quota Display** dans la barre de menus.
2. Vérifiez que Codex.app est connecté avec un compte ChatGPT.
3. Dans **Paramètres → API et connexions → Connexions**, choisissez **Autoriser Claude Desktop…** si vous
   utilisez Claude. macOS peut demander l’accès à `Claude Safe Storage`.
   Choisissez **Toujours autoriser** pour conserver cet accès. Depuis la 1.0.25,
   le Companion garde la même identité de signature entre les versions. Une
   nouvelle autorisation est nécessaire au passage depuis une ancienne signature.
4. Choisissez **Actualiser les quotas**.

Sur le Mac source, ouvrez **Paramètres → API et connexions → Connexions**, puis **Connecter Gemini…**, **Connecter OpenAI Platform…** ou **Connecter Claude Console…**. Choisissez le compte ou l’organisation dans la fenêtre du fournisseur. Après la première synchronisation, vous pouvez fermer la fenêtre. Lors d’une mise à niveau depuis une version utilisant Chrome pour Gemini ou Claude Console, reconnectez ces services une fois dans le Companion. Grok conserve sa connexion via Chrome.

La carte Claude distingue les crédits API achetés des crédits mensuels. Le montant mensuel utilisé et le total accordé sont indiqués en USD, avec l’expiration lorsqu’elle est fournie. Si la lecture échoue ou date de plus de quinze minutes, **≈** signale la dernière valeur connue. Un montant inconnu s’affiche **—**.

Pour les crédits API mensuels OpenAI (Companion 1.1.17 et Chrome 1.0.4), choisissez
**Paramètres → API et connexions → Connexions → Connecter OpenAI Platform…** sur le Mac source. Connectez-vous dans
la fenêtre et sélectionnez l’organisation liée à l’abonnement ChatGPT. La session
reste dans le stockage WebKit local; les montants, dates et l’identifiant de
l’organisation sont transmis aux clients, sans la session. La ligne **API** affiche le montant utilisé / réellement accordé en USD
et l’expiration UTC, séparément des crédits Work/Codex. Le premier versement peut
être proratisé : aucun solde de 200 $ n’est présumé. La page est relue toutes les
cinq minutes; **≈** signale un solde non actualisé depuis quinze minutes et **—**
une donnée inconnue. Ce lecteur dépend de la réponse privée de facturation de
Platform; reconnectez cette fenêtre si la session expire. Les mini-écrans doivent
utiliser le firmware du 17 novembre 2026 ou une version plus récente.

Par défaut, le menu montre seulement le tableau de bord et une ligne
**Paramètres**. Les réglages sont regroupés dans **Affichage** (fournisseurs,
fenêtre permanente et premier plan), **API et
connexions** (source, copie de la configuration, démarrage automatique et
comptes), **Mini-écrans** (veille) et **Mises à jour**. L’actualisation des
quotas, les informations de l’application et la commande pour quitter restent
directement accessibles dans **Paramètres**.

Dans **Paramètres → Barre de menus**, choisissez les fournisseurs, les icônes
et les limites à afficher pour chacun : **5 h**, **hebdomadaire** et, pour Claude,
**Fable uniquement**. Plusieurs limites peuvent être cochées; elles apparaissent
dans cet ordre et leur nom est précisé au survol. Ces choix sont propres à ce Mac
et indépendants de l’affichage des cartes et des mini-écrans.

La barre reste monochrome, avec des icônes de 16 points et une largeur ajustée au
contenu. Le séparateur reste visible lorsque les deux fournisseurs sont affichés.

## Utiliser une source distante

Une seule installation peut servir plusieurs mini-écrans et Companions :

1. Sur le Mac source, connectez Codex.app et Claude Desktop, puis autorisez les
   fournisseurs dans **Connexions**.
2. Choisissez **Copier la configuration API**.
3. Sur chaque Companion client, ouvrez **Source des quotas…**, puis saisissez
   l’adresse et le jeton copiés.
4. Utilisez la même adresse et le même jeton dans le portail de configuration
   des mini-écrans.

Sur le Mac source, **Paramètres → API et connexions → Clé API de ce Mac…**
permet de modifier la clé servie ou de restaurer une ancienne clé après une
réinstallation. Le changement prend effet immédiatement. Tous ses clients
doivent utiliser cette même clé. **Copier la configuration API** reste disponible
sur un Companion client même lorsque la source est hors ligne ou refuse sa clé.

En mode distant, les connexions aux fournisseurs sont gérées uniquement par le
Mac source. Le pont du Mac client reste disponible, mais ne lance plus de
lectures locales des fournisseurs tant qu’une source distante est configurée.
L’action **Actualiser les quotas** du client demande une nouvelle lecture à cette source. Le choix des fournisseurs affichés est aussi enregistré
sur la source : tous les Companions et mini-écrans adoptent le même affichage.

## Diagnostic des actualisations

À partir de la version 1.0.23, le Companion et le pont source signalent leurs
échecs d’actualisation à GlitchTip : type d’erreur, code HTTP ou système,
version de l’application et de macOS/Python, mode local ou distant, temps
écoulé depuis la dernière lecture et identifiant aléatoire de session.
À partir de la version 1.1.12, un refus de lecture peut aussi inclure un contexte
`provider_failure` : étape (`initialize` ou `quota_read`), transport, méthode
JSON-RPC autorisée, code JSON-RPC autorisé ou statut HTTP réel, et catégorie
de cause filtrée. Une cause non reconnue reste `unknown`; aucun statut HTTP
n’est déduit du texte d’un refus JSON-RPC local. Les messages et données bruts
du fournisseur ne sont pas joints au diagnostic.
Les erreurs du pont incluent les noms des fichiers/fonctions concernés, sans
chemin personnel ni variables locales.

Aucun jeton, compte, adresse de source, pourcentage de quota, contenu de
conversation ou sortie brute des fournisseurs n’est transmis. GlitchTip tronque l’adresse IP de connexion avant de l’associer
à l’événement. Une même erreur est limitée
à un envoi par quinze minutes et par processus. Les envois se font en arrière-plan;
un échec de GlitchTip n’interrompt pas l’actualisation.

Décochez **Paramètres → Partager les erreurs techniques** pour désactiver
l’envoi du Companion et du pont sur ce Mac. En mode distant, ce réglage doit
être désactivé séparément sur le Mac source. Pour un pont sans Companion,
créez le fichier vide
`~/Library/Application Support/Quota Display/diagnostics-disabled`.

Le choix de désactivation et la limitation de fréquence s’appliquent également
à ces nouveaux champs. Les envois échoués ne sont pas conservés dans une file
sur disque : le diagnostic ne garantit pas l’enregistrement de chaque incident.

La collecte commence après la mise à jour; elle ne récupère pas les erreurs
anciennes. Mettez aussi à jour le Mac source lorsqu’il est distinct du client.
Les mini-écrans n’envoient pas de diagnostic directement.

## Lecture des quotas Claude

Pour Claude, le pont privilégie le cache récent du Companion connecté à
Claude Desktop. En son absence, il lit les quotas JSON avec la session Claude
Code conservée dans le trousseau. Il n’exécute pas de requête de modèle et ne
renouvelle pas les jetons des autres applications. Une session expirée doit
être renouvelée dans Claude Code ou Claude Desktop. Les fenêtres absentes ne reçoivent aucune valeur inventée;
la section 5 h disparaît lorsqu’elle n’est pas fournie.
