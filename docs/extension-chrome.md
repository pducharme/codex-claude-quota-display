# Extension Chrome

[← Retour à l’accueil](../README.md)

## Installer l’extension Chrome

L’extension reprend le tableau de bord du Companion : quotas, forfaits, Fable,
mascottes animées, resets en banque et soldes de crédits. Cliquez sur une carte pour consulter les
dates des resets, puis appuyez sur **Échap** pour revenir. Le Mac source doit
rester allumé et son pont API accessible; il conserve les sessions Codex et Claude
et collecte leurs quotas.

1. Téléchargez le ZIP de l’extension depuis la
   [release Chrome 1.0.4](https://github.com/pducharme/codex-claude-quota-display/releases/tag/chrome-v1.0.4),
   puis décompressez-le. Les [sources sont dans `chrome-extension/`](../chrome-extension/).
2. Ouvrez `chrome://extensions`, activez le **Mode développeur**, puis choisissez
   **Charger l’extension non empaquetée** et sélectionnez le dossier décompressé
   contenant `manifest.json` — ou le dossier `chrome-extension/` de ce dépôt.
   Les mises à jour automatiques depuis le Chrome Web Store dépendent de la
   validation de Google; le ZIP de cette release permet une installation manuelle.
3. Épinglez **Quota Display — Companion** dans le menu des extensions de Chrome,
   puis cliquez sur son icône.
4. Sur le Mac source, choisissez **Paramètres → API et connexions → Copier la
   configuration API**.
5. Dans les paramètres de l’extension, collez les deux lignes **Adresse:** et
   **Jeton:**, puis choisissez **Enregistrer et connecter**. Autorisez Chrome à
   accéder à l’hôte choisi.

**Paramètres** permet d’actualiser les quotas sur le Mac source, d’ouvrir une
fenêtre permanente et de choisir la limite affichée en pourcentage sur l’icône
Chrome. Les réglages **Affichage** et **Mini-écrans — Veille** sont enregistrés
sur la source et partagés avec ses autres clients et mini-écrans. La fenêtre
Chrome ne propose pas le mode natif « toujours au premier plan ».

L’adresse et la clé API sont conservées dans `chrome.storage.local`, dans ce
profil Chrome, sans synchronisation. L’extension contacte uniquement le Mac
configuré; elle ne contient ni télémétrie ni suivi de navigation. Consultez sa
[politique de confidentialité](../chrome-extension/PRIVACY.md). Utilisez l’API HTTP
uniquement sur un réseau de confiance ou un VPN, sans exposer le port sur Internet. Le Designer, les
connexions aux fournisseurs et services, ainsi que les fonctions système et les
mises à jour du Companion restent gérés sur le Mac.

Pour vérifier le client avec Node.js : `node --test chrome-extension/test.mjs`.
Pour créer le ZIP du Web Store et son SHA-256 :
`python3 chrome-extension/package.py` (sortie dans `dist/`).
