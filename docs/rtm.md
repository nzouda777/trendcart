Ce que vous devez faire, dans l'ordre

1. Autoriser l'écriture du champ : Paramètres › Données personnalisées › Clients › Birth date. Activez le champ standard s'il ne l'est pas, puis réglez « Accès aux comptes clients » sur « Lecture et écriture ».
   - Si cette option n'existe pas pour le champ standard, créez un champ custom.birth_date de type Date avec cet accès. Indiquez ensuite custom et birth_date dans les réglages du bloc (étape 5).
2. Créer l'app et l'envoyer :
! cd "C:\Users\F3LX COMPUTERS\Desktop\rotmina-birthday-app" && shopify app deploy
   Choisissez « Create a new app », nommez-la par exemple « Rotmina Birthday », puis confirmez. Vérifiez ensuite que shopify.app.toml contient toujours la ligne scopes = "customer_read_customers,customer_write_customers".
3. Données client protégées : dans le Dev Dashboard (tableau de bord développeur), ouvrez l'app › API access › Protected customer data. Demandez l'accès en donnant une raison (par exemple « personnalisation / marketing »). Sans cet accès, l'enregistrement échoue.
4. Installer l'app sur votre boutique : dans Distribution, choisissez la distribution personnalisée pour votre boutique, puis ouvrez le lien d'installation.
5. Placer le bloc : Paramètres › Paiement › Personnaliser (espace client) › page Profil › ajouter le bloc « Anniversaire », puis enregistrer.

Côté page compte du thème

- Désactivez « Show birthday » dans la section compte. Sinon la date est demandée deux fois, et ces champs dépendent toujours du formulaire newsletter qui pose problème.
- Quand le client est connecté, le bouton « Profil » de la page compte mène directement à la carte.
- Le chargement infini à l'envoi avec la case cochée n'est pas corrigé. Je peux simplifier ce formulaire pour qu'il mène seulement à la connexion, et laisser la newsletter au popup.

Points à vérifier en test

- Si la carte affiche « Impossible d'enregistrer… », c'est presque toujours l'étape 1 (accès en écriture) ou l'étape 3 (données protégées). Dites-moi le message exact et je regarde.
- Je n'ai pas vérifié que le champ standard facts.birth_date accepte l'accès en écriture pour les comptes clients. C'est pour ça que les réglages du bloc permettent de pointer vers custom.birth_date si besoin.
- Le workflow Flow avec les tags n'est plus nécessaire. Pour les anniversaires, un workflow Flow quotidien pourra cibler les clients dont la Birth date tombe ce jour-là. Je peux vous écrire le prompt Sidekick correspondant.