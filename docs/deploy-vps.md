# Déployer Trendcart sur un VPS (Docker)

Ce guide met Trendcart en production sur un VPS Linux avec Docker Compose :

| Service | Rôle |
| --- | --- |
| `app` | Serveur Next.js (build `standalone`, utilisateur non-root, healthcheck) |
| `caddy` | Reverse proxy + HTTPS automatique (Let's Encrypt), redirection `www` → domaine |
| `cron` | Remplace Vercel Cron : appelle `/api/cron/*` avec `CRON_SECRET` |
| `tools` | Conteneur ponctuel : migrations Drizzle et CLI admin |

Fichiers concernés : `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `docker/Caddyfile`,
`docker/cron.sh`. Le build Vercel n'est pas modifié (le mode `standalone` n'est activé que par
`NEXT_OUTPUT=standalone`, positionné dans le Dockerfile).

## Ce qui change par rapport à Vercel

- **Base de données : Neon reste obligatoire.** Le code utilise le driver
  `@neondatabase/serverless` (WebSocket), qui ne parle qu'à Neon. Le VPS héberge l'application,
  Neon héberge Postgres. Un Postgres auto-hébergé demanderait de changer `lib/db/client.ts` et
  `lib/db/cli-db.ts` (driver `pg`) — hors du périmètre de ce guide.
- **Pipeline : `PIPELINE_ENGINE=inline`** (forcé dans `docker-compose.yml`). Vercel Workflow a
  besoin d'une infrastructure Vercel ; sur un VPS les étapes s'exécutent dans la requête, sans
  limite de durée serverless.
- **Crons :** le conteneur `cron` reprend `vercel.json` (heures UTC). `tiktok-stats` tourne
  **toutes les heures** (sur Vercel il était quotidien).
- **Pas de stockage de fichiers** : rien à monter en volume pour l'app (conforme à la règle
  « aucune vidéo stockée chez nous »). Seul Caddy garde ses certificats dans un volume.
- **Rate limits :** sans Upstash, les limites sont en mémoire du process. Avec un seul conteneur
  `app` c'est acceptable ; renseignez Upstash si vous montez plusieurs instances.

## 1. Prérequis

- Un VPS Ubuntu 24.04 (ou Debian 12), **2 vCPU / 4 Go RAM minimum** (le `next build` est
  gourmand ; avec 2 Go, ajoutez du swap, voir étape 2).
- Un nom de domaine dont vous gérez le DNS.
- Une base **Neon** (chaîne de connexion *pooled*).
- Les clés des services (Shopify, TikTok, IA, Resend, Stripe…), voir
  [production-env.md](production-env.md).

## 2. Préparer le serveur

Connectez-vous en SSH (`ssh root@IP_DU_VPS`), puis :

```bash
# Mises à jour + outils
apt update && apt upgrade -y
apt install -y git ufw ca-certificates curl

# Utilisateur de déploiement (évite de tout faire en root)
adduser deploy
usermod -aG sudo deploy

# Pare-feu : SSH + HTTP + HTTPS uniquement
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw allow 443/udp
ufw enable

# Swap de 2 Go (recommandé si le VPS a ≤ 4 Go de RAM)
fallocate -l 2G /swapfile && chmod 600 /swapfile
mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

Installez Docker (méthode officielle) :

```bash
curl -fsSL https://get.docker.com | sh
usermod -aG docker deploy
```

Reconnectez-vous en `deploy` (`ssh deploy@IP_DU_VPS`) et vérifiez : `docker compose version`.

> Conseil sécurité : ajoutez votre clé SSH (`ssh-copy-id deploy@IP_DU_VPS`) puis désactivez la
> connexion par mot de passe et root dans `/etc/ssh/sshd_config`
> (`PasswordAuthentication no`, `PermitRootLogin no`), puis `sudo systemctl restart ssh`.

## 3. DNS

Chez votre registrar, créez :

| Type | Nom | Valeur |
| --- | --- | --- |
| A | `@` | IP du VPS |
| A | `www` | IP du VPS |

(Ajoutez des enregistrements `AAAA` si le VPS a une IPv6.) Attendez la propagation
(`ping votredomaine.com` doit répondre avec l'IP du VPS) **avant** de démarrer Caddy, sinon
Let's Encrypt échoue.

## 4. Récupérer le code

```bash
cd ~
git clone <URL_DU_DEPOT_GIT> trendcart
cd trendcart
```

(Dépôt privé : utilisez une *deploy key* SSH en lecture seule ou un token GitHub.)

## 5. Configurer les variables (`.env`)

```bash
cp .env.example .env
chmod 600 .env
nano .env
```

Le fichier `.env` sert à la fois à Docker Compose (variables `DOMAIN`, `NEXT_PUBLIC_SITE_URL`) et
aux conteneurs. **Ajoutez** en tête :

```dotenv
# Domaine servi par Caddy (sans https://, sans www)
DOMAIN=votredomaine.com
```

Puis renseignez au minimum :

| Variable | Valeur |
| --- | --- |
| `NEXT_PUBLIC_SITE_URL` | `https://votredomaine.com` (intégré **au build** : rebuild si vous le changez) |
| `DATABASE_URL` | Chaîne Neon *pooled* (`postgresql://…-pooler…/neondb?sslmode=require`) |
| `BETTER_AUTH_SECRET` | `openssl rand -base64 32` |
| `ENCRYPTION_KEY` | `openssl rand -base64 32` (32 octets base64). **Ne jamais perdre** : les tokens chiffrés deviennent illisibles |
| `INTEGRATIONS_MODE` | `live` |
| `AI_MODE` | `live` (ou laissez vide) |
| `CRON_SECRET` | `openssl rand -hex 32` (hexadécimal : pas de caractères spéciaux) |
| `RESEND_API_KEY`, `MAIL_FROM` | Obligatoires en mode `live` (emails de vérification/invitation) |
| Shopify, TikTok, IA, SerpApi, Firecrawl, Stripe | Voir `.env.example` et [production-env.md](production-env.md) |

Ne mettez **pas** `PIPELINE_ENGINE` (forcé à `inline` par Compose) ni `VERCEL*`.

> Attention : sur Vercel, l'app refuse de démarrer en production avec `INTEGRATIONS_MODE=mock`.
> Ce garde-fou repose sur `VERCEL_ENV` et **ne s'applique pas sur un VPS** : vérifiez vous-même
> que `INTEGRATIONS_MODE=live`.

## 6. Construire et migrer la base

```bash
# Build des images (app + outils). Compte 3 à 8 min selon le VPS.
docker compose build
docker compose --profile tools build tools

# Appliquer les migrations Drizzle sur Neon (à refaire à chaque mise à jour)
docker compose run --rm tools
```

La dernière commande exécute `pnpm db:migrate` et doit se terminer sans erreur.

## 7. Démarrer

```bash
docker compose up -d
docker compose ps          # app "healthy", caddy et cron "running"
docker compose logs -f app # Ctrl+C pour quitter
```

Ouvrez `https://votredomaine.com` : Caddy obtient le certificat automatiquement au premier
accès (voir `docker compose logs caddy` en cas de souci).

## 8. Créer le compte administrateur de la plateforme

```bash
docker compose run --rm tools pnpm admin:create --email vous@domaine.com --name "Votre Nom"
```

Le mot de passe (12 caractères min.) est demandé de façon masquée. Pour le réinitialiser :
`docker compose run --rm tools pnpm admin:password --email vous@domaine.com`.

> `pnpm db:seed` est refusé en production : ne l'utilisez pas sur le VPS.

## 9. Brancher les services externes sur le nouveau domaine

Remplacez l'ancienne URL (Vercel) par `https://votredomaine.com` partout :

- **Shopify** (Partner Dashboard / `shopify.app.toml`) : App URL
  `https://votredomaine.com/api/shopify/launch`, redirection
  `https://votredomaine.com/api/shopify/callback`, URL des webhooks.
- **TikTok** : redirection OAuth Marketing API `https://votredomaine.com/api/tiktok/ads/callback`,
  Login Kit `https://votredomaine.com/api/tiktok/login/callback`.
- **Shopify webhooks** : `https://votredomaine.com/api/shopify/webhooks`.
- **Stripe** : webhook `https://votredomaine.com/api/stripe/webhook`, puis copiez son
  `whsec_…` dans `STRIPE_WEBHOOK_SECRET`.
- **Resend** : domaine d'envoi vérifié pour `MAIL_FROM`.

Après toute modification de `.env` : `docker compose up -d` (recrée les conteneurs concernés).
Si c'est `NEXT_PUBLIC_SITE_URL` qui change : `docker compose build app && docker compose up -d`.

## 10. Vérifications

```bash
# Site et en-têtes de sécurité
curl -I https://votredomaine.com

# Un cron répond (401 sans secret = protection OK)
curl -s -o /dev/null -w "%{http_code}\n" https://votredomaine.com/api/cron/purge-images

# Lancer un cron à la main dans le conteneur
docker compose exec cron /usr/local/bin/hit purge-images

# Journal des crons
docker compose logs -f cron
```

Puis dans l'app : inscription → email reçu → connexion d'une boutique Shopify → import d'une
vidéo TikTok.

## 11. Mettre à jour l'application

```bash
cd ~/trendcart
git pull
docker compose build
docker compose --profile tools build tools
docker compose run --rm tools     # migrations AVANT de redémarrer l'app
docker compose up -d
docker image prune -f             # supprime les anciennes images
```

Interruption de quelques secondes pendant le redémarrage du conteneur `app`.

**Retour arrière :** `git checkout <commit_précédent>` puis les mêmes commandes. Attention, les
migrations Drizzle ne sont pas annulées automatiquement : prévoyez une branche Neon (ou un point
de restauration Neon) avant toute migration risquée.

## 12. Exploitation

| Besoin | Commande |
| --- | --- |
| État des services | `docker compose ps` |
| Logs (100 dernières lignes) | `docker compose logs --tail 100 app` |
| Redémarrer l'app | `docker compose restart app` |
| Tout arrêter | `docker compose down` (les certificats restent dans le volume) |
| Espace disque | `docker system df` |
| Shell dans l'app | `docker compose exec app sh` |

- **Logs** : rotation automatique (10 Mo × 5 fichiers par service).
- **Redémarrage auto** : `restart: unless-stopped` + Docker démarre au boot du VPS.
- **Sauvegardes** : la base est sur Neon (PITR inclus selon votre offre). Sauvegardez aussi votre
  `.env` dans un gestionnaire de secrets — surtout `ENCRYPTION_KEY`.
- **Erreurs** : renseignez `SENTRY_DSN` pour la remontée d'erreurs.
- **Mises à jour de sécurité du VPS** : `sudo apt install unattended-upgrades`.
- **Rotation de `ENCRYPTION_KEY`** : format `2:<nouvelle>,1:<ancienne>` (voir `.env.example`).

## Annexe : comment fonctionnent les crons

Sur Vercel, les crons étaient déclarés dans `vercel.json` et déclenchés par Vercel. Sur le VPS,
c'est le **conteneur `cron`** de `docker-compose.yml` qui s'en charge :

1. Il part d'une image `alpine` et exécute `docker/cron.sh` au démarrage.
2. Le script installe `curl`, écrit la table cron et lance `crond` (le démon cron de BusyBox)
   au premier plan.
3. À chaque échéance, `crond` appelle la route de l'app **via le réseau Docker interne**
   (`http://app:3000/api/cron/<nom>`), avec l'en-tête
   `Authorization: Bearer $CRON_SECRET`. Les routes refusent toute requête sans ce secret.
4. Le résultat (JSON renvoyé par la route, ou `FAILED`) part dans les logs du conteneur.

| Job | Planning (UTC) | Rôle |
| --- | --- | --- |
| `tiktok-token-refresh` | `15 3 * * *` (chaque jour à 03:15) | Rafraîchit les tokens TikTok avant expiration |
| `tiktok-stats` | `5 * * * *` (toutes les heures à hh:05) | Synchronise les stats horaires des campagnes lancées |
| `purge-images` | `30 2 * * *` (chaque jour à 02:30) | Supprime les images importées qui attendent une page Shopify depuis trop longtemps (`PENDING_IMAGE_TTL_DAYS`) |

Commandes utiles :

```bash
docker compose logs -f cron                            # voir les exécutions
docker compose exec cron cat /etc/crontabs/root        # planning actif
docker compose exec cron /usr/local/bin/hit tiktok-stats   # lancer un job à la main
```

**Modifier un planning ou ajouter un job :** éditez le bloc `crontabs/root` dans
`docker/cron.sh` (la route doit exister sous `app/api/cron/<nom>/route.ts` et vérifier
`CRON_SECRET`), puis `docker compose up -d --force-recreate cron`. Pas besoin de rebuild :
le script est monté en volume.

À savoir :
- Si `CRON_SECRET` est vide, le conteneur affiche un avertissement et ne lance aucun job.
- Si l'app est arrêtée au moment d'une échéance, le job échoue (journalisé) et n'est pas
  rejoué : il repartira à l'échéance suivante.
- `vercel.json` n'est plus lu sur le VPS. Il ne sert que si vous redéployez sur Vercel.

## Dépannage

| Symptôme | Cause probable / solution |
| --- | --- |
| `Set DOMAIN in .env` au lancement de Compose | Ajoutez `DOMAIN=` et `NEXT_PUBLIC_SITE_URL=` dans `.env` |
| Build tué (`exit code 137`) | Mémoire insuffisante : ajoutez du swap (étape 2) |
| Certificat HTTPS non obtenu | DNS pas encore propagé, ou ports 80/443 fermés (UFW, pare-feu de l'hébergeur) |
| `DATABASE_URL is not set` | Variable absente de `.env`, puis `docker compose up -d` |
| Erreur de connexion à la base | Utilisez une URL **Neon** (le driver ne supporte pas un Postgres classique) |
| Liens d'email / OAuth vers la mauvaise URL | `NEXT_PUBLIC_SITE_URL` (rebuild) ou `BETTER_AUTH_URL` incorrects |
| « Invalid origin » à la connexion | Ajoutez l'origine dans `BETTER_AUTH_TRUSTED_ORIGINS` |
| Crons en 401 | `CRON_SECRET` vide ou différent : `docker compose up -d cron` après correction |
| Les tokens Shopify/TikTok ne se déchiffrent plus | `ENCRYPTION_KEY` a changé : restaurez l'ancienne clé |
