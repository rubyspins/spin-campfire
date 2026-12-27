# Third-party code

| Source | Used in | License |
| --- | --- | --- |
| [basecamp/once-campfire](https://github.com/basecamp/once-campfire) | Schema, behavior, names, `views/`, `frontend/`, `public/` | [MIT](LICENSE-CAMPFIRE) |
| [makevoid/once-campfire-roda](https://github.com/makevoid/once-campfire-roda) `688f5c4` | `campfire/content.rb`, `campfire/ui/`, the Rails-free form of `views/`, `frontend/` and `public/` | [MIT](LICENSE-CAMPFIRE) |
| [roundhouse-rb/campfire-once-ruby-ractor](https://github.com/roundhouse-rb/campfire-once-ruby-ractor) | `campfire/store/schema.rb` | [MIT](LICENSE-CAMPFIRE) |
| [rubyspins/spinel-bcrypt](https://github.com/rubyspins/spinel-bcrypt) `079b46f`, a fork of [roundhouse-rb/spinel-bcrypt](https://github.com/roundhouse-rb/spinel-bcrypt) | `spin.lock` (password hashes for native builds) | Public domain |
| [roundhouse-rb/spinel-ruby-vips](https://github.com/roundhouse-rb/spinel-ruby-vips) `e718949` | `spin.lock` (libvips binding for native builds) | MIT |
| [roundhouse-rb/spinel-rqrcode](https://github.com/roundhouse-rb/spinel-rqrcode) `37a2d80` | `spin.lock` (QR codes for native builds) | MIT |

Both ports ship Campfire's own license file. Add a row here when you copy from another source.

## Programs in the container image

The image builds a small [FFmpeg](https://github.com/FFmpeg/FFmpeg) (LGPL 2.1 or later) for video stills and
ships its license in `licenses/ffmpeg/`. `pdftoppm` comes from Ubuntu's poppler-utils (GPL).

## Browser libraries in `public/assets/`

| Library | License |
| --- | --- |
| Turbo | [MIT](licenses/Turbo.txt) |
| Stimulus | [MIT](licenses/Stimulus.txt) |
| Action Cable client | [MIT](licenses/Action-Cable-JavaScript.txt) |
| Request.js | [MIT](licenses/Request-JS.txt) |
| Lexxy | [MIT](licenses/Lexxy.txt) |
| Lexical, in Lexxy | [MIT](licenses/Lexical.txt) |
| Prism, in Lexxy | [MIT](licenses/Prism.txt) |
| Marked, in Lexxy | [MIT](licenses/Marked.txt) |
| DOMPurify, in Lexxy | [Apache 2.0 or MPL 2.0](licenses/DOMPurify.txt) |
| highlight.js | [BSD 3-Clause](licenses/Highlight-js.txt) |
