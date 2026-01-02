# Steam Proton - Assistant de compatibilité NTFS

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Bash](https://img.shields.io/badge/Bash-4.0%2B-green.svg)](https://www.gnu.org/software/bash/)

> Résoudre de manière transparente les problèmes de compatibilité de Steam Proton sur les partitions NTFS via des bind mounts

Français | **[English](README.md)**

---

## 🎮 Le Problème

Faire tourner des jeux Steam avec Proton sur des partitions NTFS sous Linux cause plusieurs problèmes :

- **Liens symboliques non supportés** - Proton nécessite le support des symlinks pour gérer les préfixes Wine
- **Sensibilité à la casse** - NTFS est insensible à la casse alors que beaucoup de jeux Linux s'attendent à un système sensible à la casse
- **Problèmes de permissions** - NTFS ne gère pas correctement les permissions Linux
- **Dégradation des performances** - Les pilotes NTFS basés sur FUSE (ntfs-3g) peuvent être plus lents pour les I/O intensifs

Cela se manifeste généralement par :
- Des jeux qui refusent de se lancer
- Des crashs pendant le gameplay
- Des sauvegardes manquantes ou corrompues
- De mauvaises performances lors de la compilation des shaders

## 💡 La Solution

Ce script crée un **bind mount transparent** qui redirige les données de compatibilité Proton de Steam (`compatdata`) depuis votre partition NTFS vers votre système de fichiers Linux natif (ext4/btrfs/etc.), tout en gardant Steam pointant vers l'emplacement original.

### Comment ça marche

```
Avant :
  Steam → /mnt/GamingDisk/steamapps/compatdata (NTFS - problématique)

Après :
  Steam → /mnt/GamingDisk/steamapps/compatdata (bind mount)
          ↓
          ~/.local/share/Steam-Compat/GamingDisk_compatdata (ext4 - fonctionne parfaitement)
```

Steam continue de voir `compatdata` sur votre disque externe, mais les données réelles se trouvent sur votre système de fichiers Linux où Proton fonctionne parfaitement.

## � Détails Techniques : Pourquoi ça marche

### Pourquoi rediriger le `compatdata` ?

Le dossier `compatdata` contient les **préfixes Wine** de Proton. Chaque jeu a son propre environnement Windows simulé. Sur NTFS, ces problèmes surgissent :

- **Liens symboliques** : Proton crée des symlinks pour gérer les DLLs Windows. NTFS ne les supporte pas nativement (nécessite des privilèges spéciaux sous Windows).
- **Permissions POSIX** : Les scripts de configuration Wine nécessitent des permissions exécutables (`chmod +x`). NTFS ne les préserve pas correctement.
- **Case-sensitivity** : Certains jeux vérifient des fichiers avec une casse spécifique. NTFS traite `Config.ini` et `config.ini` comme identiques.

### Pourquoi rediriger le `shadercache` ?

**Le problème** : Les jeux modernes compilent des shaders à la volée. Vulkan et DirectX créent des **fichiers de cache** pour accélérer les lancements suivants.

**Sur NTFS** :
- Les **transactions NTFS** via FUSE sont lentes et peuvent se corrompre
- Les **fichiers temporaires** avec des noms générés (ex: `shader_XYZ.tmp`) causent des conflits de noms
- Les **verrous de fichiers** (locking) ne fonctionnent pas correctement → crashs lors de la compilation

**Exemple réel** : Ace Combat 7 compile ~10 000 shaders au démarrage. Sur NTFS, il crashe à 30%. Sur ext4, compilation fluide.

### Le problème des fichiers `.lock`

**Contexte** : Proton/Wine crée des fichiers `.lock` pour synchroniser l'accès aux ressources partagées (registre Wine, fichiers de configuration).

**Pourquoi c'est critique** :
```bash
Jeu lance → Crée compatdata/123456/pfx/system.reg.lock
Jeu crash → Le processus meurt AVANT de supprimer le .lock
Relance   → Proton voit le .lock → "Ressource déjà utilisée" → Refuse de démarrer
```

NTFS aggrave le problème car les **handles de fichiers** ne se ferment pas proprement via FUSE. Le script nettoie automatiquement ces fichiers orphelins avant chaque montage.

### Pourquoi supprimer les sockets et FIFOs ?

**Sockets UNIX** (`-type s`) et **FIFOs** (`-type p`) sont des fichiers spéciaux Linux pour la communication inter-processus.

- **Sur ext4** : Ils se suppriment automatiquement quand le processus meurt
- **Sur NTFS via bind mount** : Si un crash laisse des résidus, ils peuvent bloquer la prochaine exécution
- **Exemple** : Un serveur audio Wine peut créer `/tmp/.wine-1000-audio` comme socket. Si le jeu crashe, le socket reste et bloque le redémarrage.

Le nettoyage préventif évite ces cas limites.

### Pourquoi le bind mount est transparent

```bash
mount --bind /home/user/.local/share/Steam-Compat/compatdata /mnt/disk/steamapps/compatdata
```

Cette commande dit au kernel Linux : "Quand un processus accède à `/mnt/disk/steamapps/compatdata`, redirige-le vers le vrai dossier sur ext4".

**Avantages** :
- ✅ Steam ne sait pas que les fichiers sont ailleurs (pas de modification de configuration)
- ✅ Transparent au niveau système (fonctionne avec tous les jeux)
- ✅ Performance native ext4 (pas de couche FUSE)
- ✅ Aucun impact sur les autres dossiers de Steam (comme `common/` qui contient les binaires des jeux)

## �📋 Prérequis

- **Linux** (n'importe quelle distribution)
- **Bash 4.0+**
- **Privilèges root** (sudo)
- **Steam** installé
- Une **partition NTFS** avec une bibliothèque Steam

### Dépendances optionnelles

- `gum` - Prompts interactifs améliorés (recommandé)
- `fzf` - Sélection interactive alternative
- `rsync` - Copie de données plus rapide avec progression (utilise `cp` par défaut)

Installer les outils optionnels sur Debian/Ubuntu :
```bash
sudo apt install rsync gum fzf
```

## 🚀 Installation

### Installation rapide

```bash
# Télécharger le script
curl -O https://raw.githubusercontent.com/Ikkitsuna/steam-ntfs-compat/main/gamingdisk_compat_helper.sh

# Le rendre exécutable
chmod +x gamingdisk_compat_helper.sh

# Le déplacer dans le path système (optionnel)
sudo mv gamingdisk_compat_helper.sh /usr/local/bin/steam-ntfs-compat
```

### Installation manuelle

1. Cloner ce dépôt :
```bash
git clone https://github.com/Ikkitsuna/steam-ntfs-compat.git
cd steam-ntfs-compat
```

2. Rendre le script exécutable :
```bash
chmod +x gamingdisk_compat_helper.sh
```

## 📖 Utilisation

### Utilisation basique

**Monter compatdata vers ext4 :**
```bash
sudo ./gamingdisk_compat_helper.sh
```

**Démonter quand c'est fini :**
```bash
sudo ./gamingdisk_compat_helper.sh --unmount
```

### Options avancées

```bash
# Lister tous les disques disponibles avec labels et systèmes de fichiers (pas besoin de root)
./gamingdisk_compat_helper.sh --list

# Utiliser un label de disque personnalisé
sudo ./gamingdisk_compat_helper.sh --label MonDisqueDeJeux

# Repartir de zéro sans copier les compatdata existants
sudo ./gamingdisk_compat_helper.sh --no-copy

# Prévisualiser ce qui va se passer (pas besoin de root)
./gamingdisk_compat_helper.sh --dry-run

# Afficher l'aide
./gamingdisk_compat_helper.sh --help
```

### Référence complète des commandes

```
Options :
  -l, --label LABEL       Label du disque à rechercher (défaut : GamingDisk)
  -u, --unmount          Démonter le bind mount
  -d, --dry-run          Afficher ce qui serait fait sans l'exécuter
      --list             Lister tous les disques disponibles avec leurs labels et systèmes de fichiers
      --no-copy          Ignorer la copie des compatdata existants (repartir de zéro)
  -h, --help             Afficher le message d'aide

Exemples :
  ./gamingdisk_compat_helper.sh --list              # Lister les disques disponibles (pas de sudo)
  sudo ./gamingdisk_compat_helper.sh                # Monter avec le label par défaut
  sudo ./gamingdisk_compat_helper.sh -l MonDisque   # Monter avec un label personnalisé
  sudo ./gamingdisk_compat_helper.sh --no-copy      # Monter sans copier les données
  sudo ./gamingdisk_compat_helper.sh --unmount      # Démonter le bind mount
  ./gamingdisk_compat_helper.sh --dry-run           # Prévisualisation (pas de sudo)
```

## 🔧 Exemple de workflow

```bash
# 1. Lister les disques disponibles pour trouver le label de votre disque
./gamingdisk_compat_helper.sh --list

# 2. Fermer Steam s'il tourne
# (le script vous le demandera)

# 3. Lancer le script
sudo ./gamingdisk_compat_helper.sh

# 4. Lancer Steam et jouer !
steam

# 5. Quand vous avez fini, démonter (optionnel)
sudo ./gamingdisk_compat_helper.sh --unmount
```

## ⚙️ Rendre le montage permanent (Systemd)

Le bind mount est **temporaire** et disparaît au redémarrage. Pour le rendre automatique :

### Option 1 : Service Systemd

Créer `/etc/systemd/system/steam-ntfs-compat@.service` :

```ini
[Unit]
Description=Assistant de compatibilité Steam NTFS pour %i
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/steam-ntfs-compat --label %i
ExecStop=/usr/local/bin/steam-ntfs-compat --label %i --unmount

[Install]
WantedBy=multi-user.target
```

Activer et démarrer :
```bash
sudo systemctl enable --now steam-ntfs-compat@GamingDisk.service
```

### Option 2 : Règle Udev (montage automatique au branchement)

Créer `/etc/udev/rules.d/99-steam-ntfs-compat.rules` :

```
ACTION=="add", ENV{ID_FS_LABEL}=="GamingDisk", RUN+="/usr/local/bin/steam-ntfs-compat --label GamingDisk"
```

Recharger les règles udev :
```bash
sudo udevadm control --reload-rules
```

## 🔍 Dépannage

### Le script dit "Cannot find mounted disk"

Lister tous les disques disponibles avec l'option `--list` :
```bash
./gamingdisk_compat_helper.sh --list
```

Ou vérifier manuellement :
```bash
lsblk -o LABEL,MOUNTPOINT
```

S'assurer que votre disque est monté et utiliser le bon label :
```bash
sudo ./gamingdisk_compat_helper.sh --label VOTRE_VRAI_LABEL
```

### Les jeux ne se lancent toujours pas

1. Vérifier que le bind mount est actif :
```bash
mount | grep compatdata
```

2. Vérifier les permissions des fichiers :
```bash
ls -la ~/.local/share/Steam-Compat/
```

3. Consulter les logs :
```bash
cat ~/.local/share/gamingdisk_compat.log
```

### Erreurs de permission refusée

S'assurer de lancer avec `sudo` :
```bash
sudo ./gamingdisk_compat_helper.sh
```

### Avertissement Steam en cours d'exécution

Le script nécessite que Steam soit fermé pour éviter la corruption des données. Fermer Steam avant de lancer le script.

## 📊 Comparaison : Avant vs Après

| Aspect | NTFS (Avant) | Bind Mount (Après) |
|--------|--------------|-------------------|
| Liens symboliques | ❌ Non supportés | ✅ Support complet |
| Sensibilité casse | ❌ Insensible | ✅ Sensible à la casse |
| Permissions | ❌ Limitées | ✅ ACL Linux complet |
| Performance | ⚠️ Overhead FUSE | ✅ Système de fichiers natif |
| Compatibilité Proton | ❌ Problèmes fréquents | ✅ Fonctionne parfaitement |
| **Shaders** | ❌ Crashs au chargement | ✅ Compilation fluide sur ext4 |
| **Verrous (.lock)** | ❌ Fichiers bloquants | ✅ Auto-nettoyage au montage |

## 🛡️ Fonctionnalités de sécurité

- **Détection de Steam** - Détecte automatiquement et propose de fermer Steam
- **Préservation des données** - Copie les compatdata existants avant le montage
- **Mode dry-run** - Prévisualise les actions sans les exécuter
- **Vérification NTFS** - Avertit si la cible n'est pas NTFS
- **Journalisation** - Trace toutes les opérations dans `~/.local/share/gamingdisk_compat.log`

## 🌍 Support multi-disques

Vous pouvez utiliser différents labels pour plusieurs disques de jeux :

```bash
sudo ./gamingdisk_compat_helper.sh --label DisqueJeux1
sudo ./gamingdisk_compat_helper.sh --label DisqueJeux2
```

Chaque disque obtient son propre répertoire compatdata isolé.

## ❓ FAQ

**Q : Cela affectera-t-il mes fichiers de jeux ?**
R : Non, seules les données de compatibilité Proton (`compatdata`) sont redirigées. Vos fichiers de jeux restent sur NTFS.

**Q : Que se passe-t-il si je redémarre ?**
R : Le bind mount disparaît. Relancez le script ou configurez un service systemd pour un montage automatique.

**Q : Puis-je utiliser ceci avec plusieurs bibliothèques Steam ?**
R : Oui, le script détecte automatiquement les dossiers `steamapps` et supporte plusieurs bibliothèques sur le même disque.

**Q : Est-ce que ça marche avec Steam Deck ?**
R : Oui, mais Steam Deck utilise ext4 par défaut. Ceci est principalement pour les utilisateurs Linux desktop avec des partitions NTFS.

**Q : Et si je veux tout supprimer ?**
R : Démontez avec `--unmount`, puis supprimez optionnellement `~/.local/share/Steam-Compat/`.

**Q : Est-ce sûr ?**
R : Oui, vos données originales sont préservées. Le script copie les compatdata existants avant de créer le bind mount.

**Q : Comment trouver le label de mon disque ?**
R : Utilisez `./gamingdisk_compat_helper.sh --list` pour voir tous les disques disponibles avec leurs labels et systèmes de fichiers. Pas besoin de sudo !

**Q : Quand dois-je utiliser `--no-copy` ?**
R : Utilisez `--no-copy` si vous voulez repartir avec un préfixe Proton vierge, ou si vos compatdata existants sont corrompus. Cela ignore la copie des anciennes données et crée un répertoire compatdata vide. Note : Vos jeux devront re-télécharger les shaders et recréer les préfixes Wine.

## 🤝 Contribuer

Les contributions sont les bienvenues ! Merci de :

1. Forker le dépôt
2. Créer une branche de fonctionnalité (`git checkout -b feature/genial`)
3. Committer vos changements (`git commit -m 'Ajout fonctionnalité géniale'`)
4. Pousser vers la branche (`git push origin feature/genial`)
5. Ouvrir une Pull Request

## 📜 Licence

Ce projet est sous licence MIT - voir le fichier [LICENSE](LICENSE) pour les détails.

## 🙏 Remerciements

- Les développeurs de Steam et Proton pour rendre le gaming sur Linux possible
- La communauté Linux pour l'expertise sur les systèmes de fichiers
- Tous ceux qui ont testé et fourni des retours

## 📞 Support

- **Issues** : [GitHub Issues](https://github.com/Ikkitsuna/steam-ntfs-compat/issues)
- **Discussions** : [GitHub Discussions](https://github.com/Ikkitsuna/steam-ntfs-compat/discussions)

---

**Fait avec ❤️ pour la communauté gaming Linux**

*Si cela t'a aidé, n'hésite pas à donner une ⭐ sur GitHub !*
