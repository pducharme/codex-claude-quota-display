Firmware Quota Display — 18 décembre 2026

Corrige les coupures d’alimentation d’un mini-écran sans batterie. Le circuit de charge maintenait 4,2 V sur le connecteur de batterie vide et coupait son entrée dès que la tension USB fléchissait près de ce niveau. Une pointe de consommation du Wi-Fi sur un câble ou un port USB un peu faible suffisait : l’écran perdait son alimentation et redémarrait, parfois en boucle.

Au démarrage, le firmware arrête maintenant la charge, porte la limite de courant d’entrée à 1 A et fixe la tension d’entrée minimale à 3,9 V. Après trente secondes, il mesure le connecteur de batterie : si une batterie est présente, il rétablit la charge et les limites d’origine. Rien d’autre ne change par rapport au firmware du 17 novembre 2026.

Pour mettre à jour un mini-écran déjà configuré, écrivez uniquement **quota-display-power-2026.12.18-app.bin à 0x10000**, sans effacer la flash. Cette méthode conserve les réglages Wi-Fi, la clé API, le Designer et l’horaire de veille.

L’image **quota-display-power-2026.12.18-full.bin à 0x0** est destinée à une première installation et recouvre aussi la zone des réglages. Les deux images et leurs sommes SHA-256 sont incluses.

Validation : les trois réglages ont été mesurés avec un firmware d’essai sur un mini-écran du projet, sans batterie. Sur un port USB où il redémarrait toutes les quelques secondes, il a fonctionné huit minutes sans coupure, jusqu’à son débranchement. Les images publiées ici n’ont pas encore été flashées sur un écran, et la détection de batterie n’est couverte que par un test automatisé, faute de batterie.
