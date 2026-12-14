# Claude Code Usage pour Noctalia

Plugin Noctalia v5 (`tungsten/claudecode`) qui affiche l'usage des abonnements Claude :
limites 5 h et 7 j, tokens, coût, activité par jour (jusqu'à l'année) et par modèle,
pour plusieurs comptes et plusieurs machines. Documentation détaillée :
[`claudecode/README.md`](claudecode/README.md).

<p align="center">
  <img src="screenshots/panel.png" alt="Panneau : deux comptes, limites 5 h / 7 j, tokens, coût et machines distantes" width="480">
</p>

Dans la barre, un anneau par compte (remplissage = limite 5 h) ; un clic ouvre le panneau :

<p align="center"><img src="screenshots/bar-widget.png" alt="Widget de barre" width="216"></p>

Avec « Bar metric = Both (5h · 7d) », le centre de l'anneau montre la semaine : un camembert atténué tant qu'on suit le rythme, coloré (`tertiary`) au-dessus du rythme, disque plein (`error`) à 100 % :

<p align="center"><img src="screenshots/bar-week.png" alt="Pastilles : semaine à 56 % au-dessus du rythme, et semaine épuisée" width="208"></p>

Une fiole à 100 % déborde : le liquide passe le bord, coule le long de la paroi et goutte dans une flaque ; à la première goutte le verre se fêle et des éclats glissent au sol, et des bulles s'échappent. Quand la semaine est épuisée, la fiole 5 h passe en rouge, pleine, avec le pourcentage de la semaine, « week used up » et le compte à rebours jusqu'à sa remise à zéro (on ne peut plus rien envoyer, quelle que soit la limite 5 h) :

<p align="center"><img src="screenshots/overflow.gif" alt="Colonne d'un compte dont la semaine est épuisée : les deux fioles débordent" width="350"></p>

## Fonctions

- Deux comptes Claude Pro/Max côte à côte (limite 5 h, limite hebdo, rythme « under / over pace »).
- Fiole qui déborde à 100 % ; semaine épuisée ⇒ fiole 5 h rouge avec le pourcentage de la semaine.
- Tokens et coût par jour, semaine, mois, année ; histogramme des 7 derniers jours.
- Agrégat « All · both accounts » et usage des autres machines, synchronisé en SSH.
- Registre quotidien local pour garder l'historique au-delà des 30 jours de Claude Code.
- Widget de barre (limite 5 h en anneau, semaine au centre), panneau, tuile de bureau et d'écran de verrouillage.

## Installation

Dépendances : `jq`, `curl`, Claude Code connecté (`claude`, puis `/login`).
Pour les machines distantes : `ssh`, et `rsync` si possible (sinon repli sur `tar`).

```sh
noctalia msg plugins source add claudecode git https://github.com/tungsten-w/noctalia-claudecode
noctalia msg plugins enable tungsten/claudecode
```

Ajoute ensuite le widget « Claude Code Usage (comptes) » à la barre (Réglages → Barre),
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

### Machines distantes

La synchro (`claudecode/claude-usage-sync`) copie en SSH les transcriptions des
32 derniers jours de chaque machine dans `~/.ccs/instances/<nom>`, et ajoute la
machine au profil local connecté au même compte Anthropic. Il faut une connexion
par clé sans mot de passe (`ssh-copy-id user@hote`).

- Synchro immédiate : `noctalia msg plugin tungsten/claudecode:service all sync`
- Journal de la dernière synchro : `~/.cache/noctalia-claudecode/sync.log`
- L'ancien fichier `~/.config/claude-usage-sync/hosts` (`nom user@hote` par ligne)
  sert encore si le réglage est vide.

## Données à conserver

Claude Code efface ses transcriptions après 30 jours. Pour que la colonne « Year »
remonte plus loin, le plugin tient un registre par jour dans
`~/.local/state/noctalia-claudecode/ledger-v1/`. Ne supprime pas ce dossier ; pour
garder l'historique en changeant de PC, copie-le.

## Développement

```sh
noctalia msg plugins source add claudecode-dev path ~/dev/noctalia-claudecode
bash claudecode/tests/test-get-claude-usage.sh
python3 tools/gen-catalog.py   # après chaque changement de version dans plugin.toml
```
