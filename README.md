# BIONEX GLOBAL STOCKS — Burkina Faso

Application de bureau Windows (Electron + Vite) avec Supabase, gestion de stock, allocations, ventes/factures, accès par code, messagerie, rapports CSV, thèmes clair/sombre et français/anglais.

## 1. Installation et compilation automatique

1. Crée un dépôt GitHub vide (branche `main`).
2. Décompresse ce projet et dépose **tout le contenu** du dossier dans le dépôt.
3. Fais `git add .`, `git commit -m "BIONEX GLOBAL STOCKS v1"`, puis `git push`.
4. Le workflow `.github/workflows/build-windows.yml` démarre automatiquement à chaque push sur `main` ou `master`.
5. Dans GitHub → Actions → dernier workflow → Artifacts, télécharge `BIONEX-GLOBAL-STOCKS-Windows`. Le fichier `.exe` se trouve dans cet artefact.

Pour lancer en local : `npm install`, puis `npm run dev` (interface web de développement) ou `npm run dist` (installateur Windows).

## 2. Configuration Supabase — à faire avant le premier lancement

1. Dans Supabase → SQL Editor, colle et exécute tout le fichier `supabase/schema.sql`.
2. Dans Supabase → Authentication → Users, crée le premier utilisateur avec :
   - Email : `bionexglobalburkina@gmail.com`
   - Mot de passe initial : `bionexglobal`
   - Confirme l'adresse si l'interface le demande.
3. Exécute ensuite cette requête SQL unique pour lui donner le rôle Super Admin :

```sql
update public.profiles
set role = 'super_admin', full_name = 'BIONEX GLOBAL STOCKS', is_active = true
where email = 'bionexglobalburkina@gmail.com';
```

4. Dans Supabase → Edge Functions, déploie les deux fonctions du dossier `supabase/functions` : `access-login` et `manage-access`.
5. Vérifie que les secrets de fonctions `SUPABASE_URL`, `SUPABASE_ANON_KEY` et `SUPABASE_SERVICE_ROLE_KEY` sont présents. Supabase fournit normalement les deux premiers; ajoute le `service_role` uniquement dans les secrets Edge Functions. **Ne mets jamais le service_role dans le code de l'application ni dans GitHub.**
6. Active l'envoi d'e-mails Auth ou désactive la confirmation e-mail pour le compte initial, selon ta politique d'authentification. Les comptes créés par la fonction de gestion utilisent des identifiants techniques internes et se connectent avec leur code.

Le mot de passe initial est communiqué ici uniquement pour le bootstrap. Change-le immédiatement après la première connexion dans Paramètres. Le logiciel mémorise l'adresse e-mail localement, jamais le mot de passe.

## 3. Conservation des données pendant 90 jours

Les factures, lignes de factures et messages ont `expires_at = now() + 90 days`. Pour supprimer automatiquement les éléments expirés, active `pg_cron` dans Supabase (Database → Extensions), puis programme une tâche quotidienne qui exécute :

```sql
select public.cleanup_expired_records();
```

Les profils, codes d'accès, produits, stocks et mouvements ne sont pas soumis à cette suppression automatique. Les factures et messages expirés sont purgés; les mouvements de stock restent pour la traçabilité.

## 4. Modèle de données et règles

- Les stocks sont détenus par un compte (stock central du gestionnaire ou stock d'un agent).
- Les agents ne peuvent lire que leur propre stock et leurs factures.
- Les administrateurs et le Super Admin voient les stocks globaux.
- Les allocations et les ventes sont exécutées par des fonctions SQL transactionnelles qui contrôlent les quantités avant débit.
- Une vente faite par un administrateur est débitée du stock de l'agent sélectionné; une vente agent ne peut débiter que son propre stock.
- Les codes agents commencent par `B`, les codes administrateurs par `A`, sur 4 caractères. Ils sont stockés sous forme de hash.
- Les codes d'accès sont créés et validés côté Edge Function, jamais directement depuis le client.

## 5. Limites de cette première version

Cette livraison est une base applicative fonctionnelle et extensible. Les rapports Excel sont fournis au format CSV compatible Excel; les factures sont imprimables et peuvent être enregistrées en PDF via la boîte d'impression. Le bouton PNG utilise actuellement l'impression navigateur comme solution de secours et devra être remplacé par un export image dédié pour un export PNG natif. Les filtres avancés par période/type, l'envoi WhatsApp direct et la sélection de groupes de destinataires pour les messages restent à compléter. La connexion code repose sur un lien magique interne généré par une Edge Function et nécessite le déploiement des fonctions.

## 6. Sécurité à connaître

La clé `sb_publishable_...` intégrée dans `src/main.js` est une clé publique. Les politiques RLS doivent rester activées. Ne jamais partager la clé `service_role`. Le mot de passe Auth du Super Admin n'est pas stocké dans le SQL ni dans le dépôt. Pour une exploitation commerciale réelle, prévoir une revue de sécurité indépendante, des sauvegardes et des tests de restauration avant mise en production.


## Mise à jour – Mes Commissions

L'onglet **Mes Commissions** est disponible pour tous les rôles. Les agents voient uniquement les commissions attribuées à leur propre stock. Les administrateurs et le Super Admin peuvent consulter les commissions par bénéficiaire et par période. Les montants proviennent des commissions unitaires figées dans chaque ligne de facture au moment de la vente. Lorsqu'un manager établit une facture au nom d'un agent, la commission est attribuée à cet agent (propriétaire du stock vendu), et non au compte qui a saisi la facture.

Le nouveau SQL complet crée également la vue `public.commission_entries`, utilisée par cet onglet. Pour une nouvelle installation, exécuter le fichier `BIONEX_GLOBAL_STOCKS_SCHEMA.sql` fourni avec cette livraison dans Supabase SQL Editor avant de lancer l'application.


### Correctif SQL pgcrypto (V2 corrigée)
Le schéma active pgcrypto dans `extensions` et ajoute `extensions` au `search_path` des fonctions de validation des codes d’accès afin que `crypt()` et `gen_salt()` soient résolues sur Supabase. Les créations d’énumérations et de politiques sont protégées pour permettre une nouvelle exécution après une exécution partielle. Utiliser le fichier SQL externe `BIONEX_GLOBAL_STOCKS_SCHEMA_MAJ_CORRIGE.sql` fourni avec cette livraison.


## Correctif compilation GitHub Actions (V3)

Le script `dist` utilise désormais `electron-builder --publish never`.
Cela empêche electron-builder de tenter de publier une GitHub Release pendant la compilation.
Aucun `GH_TOKEN` ni Personal Access Token GitHub n'est nécessaire : l'installateur est simplement
produit comme artefact dans GitHub Actions → Artifacts.


## Correctif de connexion et icône Windows

Cette version corrige le rattachement du formulaire de connexion après changement de mode,
l'affichage des erreurs de session Supabase et le chargement des images en chemin relatif
dans l'application Electron installée. Le globe fourni est utilisé dans l'écran de connexion
et comme icône de l'application Windows, de l'installateur et du raccourci du bureau.

### Après avoir créé le compte Super Admin dans Supabase

1. Ouvrir **Supabase > SQL Editor**.
2. Ouvrir `supabase/repair-super-admin-profile.sql`.
3. Remplacer `REMPLACER_PAR_EMAIL_SUPER_ADMIN` par l'adresse exacte du compte.
4. Exécuter le script et vérifier que `role` vaut `super_admin` et `is_active` vaut `true`.

Ce script ne crée pas de compte Auth et ne modifie pas le mot de passe. Il répare ou crée
uniquement le profil BIONEX associé à un utilisateur déjà présent dans Supabase Auth.


## Correctif permission denied (toutes les tables)

Si l'application affiche `permission denied for table ...`, exécuter
`supabase/CORRECTIF-PERMISSIONS-COMPLET.sql` dans Supabase → SQL Editor.
RLS reste activé. Sur une nouvelle installation, `schema.sql` l'inclut déjà.


## Version Android V4

Exécuter `supabase/MISE-A-JOUR-V4.sql` une fois (inutile si déjà fait pour Windows).
Déposer tout le contenu à la racine du dépôt, y compris le dossier `.github`.
L'APK se compile à chaque push sur `main` ou `master` : Actions → Artifacts → BIONEX-GLOBAL-STOCKS-APK.
