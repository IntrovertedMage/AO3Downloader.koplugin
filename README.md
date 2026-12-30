An unofficial KOReader plugin to download and read works hosted on Archive Of Our Own, mainly just a personal project since it was something I wanted so it's really messy.
The plugins menu is found under the search tab in the top menu on the second page only while the filemanager is open.

# Features
- Browse and download from AO3 by either a singular tag or a detailed filter
- Download works by their id
- Update and delete downloaded works from the download menu
- Open downloaded works via the plugins menu to automatically track read chapters and open works at certain chapters
- Search for and open users profiles and download the users works, series, collections bookmarks and gifted works.
  - Profiles can also be open from the work search results menu by tapping the author category

# Install
1. Download the latest AO3Downloader-(version).zip file from the [most recent release](https://github.com/IntrovertedMage/AO3Downloader.koplugin/releases/latest)
2. Unzip the folder on your device and copy and paste the AO3Downloader.koplugin folder inside to the koreader plugins folder for your device.
| Device 	Plugins folder
   | Device | Plugins folder |
   |--------|----------------|
   | Kindle | `/mnt/us/koreader/plugins/` |
   | Kobo | `/mnt/onboard/.adds/koreader/plugins/` |
   | Android | `<koreader-dir>/plugins/` |
3. Restart KOReader.
4. Open KOReader's menu and find the plugins menu option, by default the plugins menu option will be under search (the magnifying glass).
5. Tap the plugins menu option (AO3 Downloader) to open the plugins main menu.

- To update the plugin simply delete the old AO3Downloader.koplugin folder from the koreader plugins folder and then copy and paste and new version folder to replace it.


This plugin can also be installed and updated using the [storefront.koplugin](https://github.com/ultimatejimmy/storefront.koplugin) plugin.

Custom archive URLs require HTTPS with a trusted certificate. The plugin uses the system CA bundle when available and the bundled Mozilla roots otherwise. Set `SSL_CERT_FILE` in KOReader's environment to use a custom CA bundle.


## Features I want to work on
- ~~Support using a AO3 account~~ - done 
- ~~Commenting and giving kudos to works right from the plugin~~ - done
- ~~View all the works by a certain author~~ - done
- Show tag bookmarks in the filter tag search menus
- Search by tags by both tapping on them in the fanfic browser menu and tapping the tags link within the epub itself
- Open a new search for works containing a certain tag by tapping the tags link in an open fanfic file
- Open up a users profile by tapping on the users link in an open fanfic file
- Improve downloaded works menu
- View and manage series, user and works subscriptions when logged in
- Option to use cookies as alternative login method
- Support for collections
- Mass download all works in series/ certain amount of works in work search results

## Screenshots
![plugin-open](example-images/plugin-open.png)
![main-menu](example-images/main-menu.png)
![search-mode-menu](example-images/search-mode-menu.png)

### Quick search
![quick-search-menu](example-images/quick-serach-mode-menu.png)
![fandom-tag-menu](example-images/fandom-tag-menu.png)
![sort-by](example-images/sort-by-menu.png)
![fanfic-browser](example-images/fanfic-browser-menu.png)

### Filter search
![filter-1](example-images/filter-sample-1.png)
![filter-2](example-images/filter-sample-2.png)
![filter-3](example-images/filter-sample-3.png)

### Reader menu
![interactions-menu](example-images/interactions-menu.png)

### Downloaded works menu
![download-menu](example-images/download-menu.png)

### Profile
![fanfic-browser-author](example-images/fanfic-browser-author.png)
![profile](example-images/profile-menu.png)
