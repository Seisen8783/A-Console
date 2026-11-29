# Store download helper

Vendored from [MECMwithShawn/Windows-Store-Offline-Environments](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments), commit `ed8a2b56e1b5704d463763ca5551f2ce25746fda`, `Download-StoreApp.ps1`, under the adjacent MIT license.

Local changes restrict download hosts to Microsoft delivery domains, require HTTPS and allow 300 seconds per file. The build calls the helper only for the free Apple Devices product in the Retail ring. It downloads original Store packages without modifying signatures. Installation remains subject to Windows package signature and deployment policy checks.
