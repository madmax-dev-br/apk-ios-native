# Changelog

O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o projeto usa [versionamento semântico](https://semver.org/lang/pt-BR/).

## [Não lançado]

## [0.1.0] - 2026-12-07

Primeira release pública.

### Adicionado
- Interpretador Dalvik em Swift: DEX, multidex, threads Java reais com lock global, exceções, reflexão e anotações.
- Framework Android sobre UIKit: Views clássicas com measure/layout nativos, Canvas em CoreGraphics (Jetpack Compose incluído), Activities, Fragments, Intents, Handler/Looper, resources e temas.
- Rede: sockets BSD, `HttpURLConnection` e OkHttp com HTTPS real (TLS em Network.framework).
- Crypto: `MessageDigest` e `Mac` via CryptoKit; `java.net.IDN`.
- Dados: SharedPreferences, SQLite, LMDB.
- 5 APKs de exemplo incluídos no app.

### Corrigido
- Cliques disparados duas vezes no iOS: o pipeline de `MotionEvent` passa a ser a única origem de cliques.
- Decodificação de imagens fora do lock da VM e desenho assíncrono do Canvas.

### Compatibilidade
- 28 de 30 APKs do catálogo de testes abrem sem falhas da VM. React Native e Flutter precisam de bibliotecas nativas (`.so`) e não rodam.
