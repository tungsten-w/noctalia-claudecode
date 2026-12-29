# AI Usage pour Noctalia : Claude, Codex, OpenCode

Plugin Noctalia v5 (`tungsten/claudecode`) qui affiche l'usage de Claude Code, Codex et
OpenCode : limites 5 h et 7 j, tokens, coût, activité par jour (jusqu'à l'année) et par
modèle, pour plusieurs comptes et plusieurs machines. Documentation détaillée :
[`claudecode/README.md`](claudecode/README.md).

<p align="center">
  <img src="screenshots/tab-all.png" alt="Onglet All : tous les comptes Claude, Codex et OpenCode, et le total" width="270">
  <img src="screenshots/panel.png" alt="Onglet Claude : deux comptes, limites 5 h / 7 j, tokens, coût et machines distantes" width="270">
  <img src="screenshots/tab-codex.png" alt="Onglet Codex : limites, tokens, coût et modèles du mois" width="270">
</p>

Dans la barre, un anneau par compte (remplissage = limite 5 h) ; un clic ouvre le panneau :

<p align="center"><img src="screenshots/bar-widget.png" alt="Widget de barre" width="216"></p>

Avec « Bar metric = Both (5h · 7d) », le centre de l'anneau montre la semaine : un camembert atténué tant qu'on suit le rythme, coloré (`tertiary`) au-dessus du rythme, disque plein (`error`) à 100 % :

<p align="center"><img src="screenshots/bar-week.png" alt="Pastilles : semaine à 56 % au-dessus du rythme, et semaine épuisée" width="208"></p>

Une fiole à 100 % déborde : le liquide passe le bord, coule le long de la paroi et goutte dans une flaque ; à la première goutte le verre se fêle et des éclats glissent au sol, et des bulles s'échappent. Quand la semaine est épuisée, la fiole 5 h passe en rouge, pleine, avec le pourcentage de la semaine, « week used up » et le compte à rebours jusqu'à sa remise à zéro (on ne peut plus rien envoyer, quelle que soit la limite 5 h) :

<p align="center"><img src="screenshots/overflow.gif" alt="Colonne d'un compte dont la semaine est épuisée : les deux fioles débordent" width="350"></p>

## Onglets

| Onglet | Contenu |
| --- | --- |
| **All** | Une petite carte par compte, tous outils confondus, la semaine empilée par outil et le total général. |
| **Claude** | Les deux comptes côte à côte, leur total et les autres machines. |
| **Codex** | Une carte par compte ChatGPT (limites 5 h et semaine), les modèles du mois, le total. |
| **OpenCode** | Tokens et coût, limite des modèles gratuits (en rouge avec l'heure du reset quand elle est atteinte ; OpenCode ne donne pas de pourcentage avant), tous les modèles utilisés dans l'année avec une jauge chacun, le total. |
| **Antigravity** | Limite de la semaine (`agy usage`), tokens de toutes les machines, coût au prix de l'API, modèles du mois. |

<p align="center"><img src="screenshots/tab-opencode.png" alt="Onglet OpenCode : tous les modèles de l'année, une barre chacun" width="360"></p>

Une jauge horizontale montre la part de chaque modèle OpenCode dans le mois (aussi dans l'onglet All) :

<p align="center"><img src="screenshots/model-share.png" alt="Jauge horizontale : la part de chaque modèle du mois" width="360"></p>

Le dernier onglet ouvert est retenu. Pour en ouvrir un précis depuis un raccourci :
`noctalia msg panel-open tungsten/claudecode:popout codex`.

### Pastilles de la barre

<p align="center"><img src="screenshots/bar-tools.png" alt="Pastilles : deux comptes Claude, Codex, OpenCode" width="208"></p>

Chaque pastille a un réglage « Profile » : un compte Claude (`default`, `pro1`…), `codex`
(`codex:2` pour le deuxième compte), `opencode`, `antigravity` ou `local`. OpenCode n'a pas de limite : son anneau
compare les tokens du jour au jour le plus chargé de l'année. Pour qu'une pastille ouvre
son onglet, dans `settings.toml` :

```toml
[widget.pill_codex.actions]
left = "panel-toggle tungsten/claudecode:popout codex"
```

## Fonctions

- Deux comptes Claude Pro/Max côte à côte (limite 5 h, limite hebdo, rythme « under / over pace »).
- Fiole qui déborde à 100 % ; semaine épuisée ⇒ fiole 5 h rouge avec le pourcentage de la semaine.
- Tokens et coût par jour, semaine, mois, année ; histogramme des 7 derniers jours.
- Agrégat « All · both accounts » et usage des autres machines, synchronisé en SSH.
- Registre quotidien local pour garder l'historique au-delà des 30 jours de Claude Code.
- Widget de barre (limite 5 h en anneau, semaine au centre), panneau, tuile de bureau et d'écran de verrouillage.

## Installation

Dépendances : `jq`, `curl`, Claude Code connecté (`claude`, puis `/login`).
Pour les onglets Codex, OpenCode et Antigravity : `python3`, et l'outil lui-même, ici ou sur une des
machines distantes. Sur Arch / CachyOS :

```sh
sudo pacman -S --needed jq curl python openai-codex opencode
codex login
```

Pour les machines distantes : `ssh`, et `rsync` si possible (sinon repli sur `tar`).

```sh
noctalia msg plugins source add claudecode git https://github.com/tungsten-w/noctalia-claudecode
noctalia msg plugins enable tungsten/claudecode
```

Ajoute ensuite le widget « AI Usage: Claude, Codex, OpenCode » à la barre (Réglages → Barre),
et éventuellement la tuile de bureau.

Mise à jour : `noctalia msg plugins update claudecode`.

## Réglages (Réglages → Plugins)

| Réglage | Rôle |
| --- | --- |
| Colonne gauche / droite | Profil de chaque colonne du panneau : `default` (`~/.claude`) ou le nom d'un dossier `~/.ccs/instances/<nom>`. |
| Titre colonne gauche / droite | Nom affiché au-dessus de chaque colonne (vide = « Pro 1 » / « Pro 2 »). |
| Machines distantes | `nom=user@hote` séparés par des espaces, ex. `serveur=moi@100.64.0.2 nas=nas@100.64.0.3`. Vide = cette machine seulement. |
| Clé SSH | Clé privée pour ces machines (`~/.ssh/ma_cle`). Vide = clés par défaut de ssh. |
| Intervalle de synchro | Minutes entre deux synchros distantes (15 par défaut). |

### Deuxième compte

Un second compte Claude se connecte dans sa propre instance :

```sh
CLAUDE_CONFIG_DIR=~/.ccs/instances/pro2 claude   # puis /login avec l'autre compte
```

`pro2` est la colonne de droite par défaut ; un autre nom se règle dans « Colonne droite ».

Si tu changes de compte dans Claude Code (`/login` quand la limite des 5 h est atteinte),
`~/.claude` suit le compte connecté : donne alors **chaque** compte à sa propre instance
(`pro1`, `pro2`) et mets ces noms dans « Colonne gauche / droite ». L'usage local de
`~/.claude` s'ajoute alors automatiquement à la colonne du compte connecté.

### Changer de compte sans se reconnecter

<p align="center"><img src="screenshots/switch.png" alt="Bouton Switch de l'onglet Claude" width="360"></p>

Quand les deux colonnes ont chacune leur instance, l'onglet Claude a un bouton **Switch**
(ou `noctalia msg plugin tungsten/claudecode:service all switch`). Il déplace la connexion de
l'autre compte dans `~/.claude` et range la précédente : chaque connexion n'existe qu'à un
seul endroit, car une copie serait invalidée au premier renouvellement. Il est donc normal
que `.credentials.json` quitte l'instance du compte en cours d'utilisation. Une connexion
dure environ un mois ; ensuite, le panneau donne la commande pour la refaire.

### Codex : comptes et coût

Le compte de `~/.codex` est pris tout seul, comme ceux des machines distantes. Un compte
de plus se connecte dans son propre dossier (la même disposition que codex-mgr et
frostalia) :

```sh
mkdir -p ~/.config/codex-accounts/homes/pro2
CODEX_HOME=~/.config/codex-accounts/homes/pro2 codex login
```

Le coût est celui qu'auraient les mêmes tokens au prix public de l'API (table LiteLLM) ;
un modèle sans prix public n'est pas compté, et le panneau l'indique. Le coût d'OpenCode
est celui qu'il enregistre lui-même.

### Machines distantes

La synchro (`claudecode/claude-usage-sync`) copie en SSH les transcriptions des
32 derniers jours de chaque machine dans `~/.ccs/instances/<nom>`, et ajoute la
machine au profil local connecté au même compte Anthropic. Il faut une connexion
par clé sans mot de passe (`ssh-copy-id user@hote`).

Pour Codex, OpenCode et Antigravity, rien n'est copié : `get-tools-usage` s'exécute sur la machine
(il lui faut `python3`) et ne renvoie que des totaux par quart d'heure et les limites ;
les jetons et les conversations n'en sortent pas.

- Synchro immédiate : `noctalia msg plugin tungsten/claudecode:service all sync`
- Journal de la dernière synchro : `~/.cache/noctalia-claudecode/sync.log`
- L'ancien fichier `~/.config/claude-usage-sync/hosts` (`nom user@hote` par ligne)
  sert encore si le réglage est vide.

## Données à conserver

Claude Code efface ses transcriptions après 30 jours. Pour que la colonne « Year »
remonte plus loin, le plugin tient un registre par jour dans
`~/.local/state/noctalia-claudecode/ledger-v1/`. Ne supprime pas ce dossier ; pour
garder l'historique en changeant de PC, copie-le. Ne supprime pas non plus le dossier
`logins/` à côté : il garde la connexion du compte mis de côté par le bouton Switch.

## Développement

```sh
noctalia msg plugins source add claudecode-dev path ~/dev/noctalia-claudecode
bash claudecode/tests/test-get-claude-usage.sh
bash claudecode/tests/test-claude-account.sh
python3 claudecode/tests/test-get-tools-usage.py
python3 tools/gen-catalog.py   # après chaque changement de version dans plugin.toml
```

## Crédits

La séparation par outil et par compte est inspirée du panneau ModelUsage de
[frostalia](https://github.com/luniiya/frostalia) ; le code de `get-tools-usage` et des
onglets est réécrit. Les fioles viennent aussi de frostalia (NLiquidBattery).
