# Changelog

## 0.1.0

First release, as the image `ghcr.io/rubyspins/spin-campfire` for linux/amd64 and linux/arm64.
Matches Campfire at [`90b3300`](https://github.com/basecamp/once-campfire/tree/90b3300) and runs
on the storage volume of a Rails Campfire install, that one or newer, and back.

From newer upstream work: a light, dark or same-as-device choice on the profile, upstream's
notice to a bot whose webhook can't be reached or answers over 1 MB, and the current password
asked for to change the password or email address. A new password ends every session and
sign-in link.

The database is at upstream [`b48ff19`](https://github.com/basecamp/once-campfire/tree/b48ff19):
a 90b3300 one is brought up to it at start, as Rails' migrations would, and Rails at either
revision opens it.
