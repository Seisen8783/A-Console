# Store download helper

Vendored from [MECMwithShawn/Windows-Store-Offline-Environments](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments), commit `ed8a2b56e1b5704d463763ca5551f2ce25746fda`, `Download-StoreApp.ps1`, under the adjacent MIT license.

Local changes restrict download hosts to Microsoft delivery domains, verify each download against the digest from HTTPS metadata and allow 300 seconds per file. The build calls the helper only for the free Apple Devices product in the Retail ring. It downloads original Store packages without modifying signatures. Installation remains subject to Windows package signature and deployment policy checks.

Microsoft may return HTTP delivery URLs for signed packages. The staging script additionally requires Windows SDK signtool verification of every package before bundling.
