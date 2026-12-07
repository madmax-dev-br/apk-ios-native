# Changelog

O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o projeto usa [versionamento semântico](https://semver.org/lang/pt-BR/).

## [Não lançado]

### Adicionado
- Reflexão de tipos genéricos lida da anotação `Signature` do DEX: `Class.getGenericSuperclass/getGenericInterfaces/getTypeParameters`, `Field.getGenericType`, `Method/Constructor.getGeneric*` (`ParameterizedType`, `TypeVariable`, `WildcardType`, `GenericArrayType`). `Class` passa a implementar `Type`. Destrava o `TypeToken` do Gson.
- `java.lang.reflect.Proxy` (com `UndeclaredThrowableException`), `Parameter`/`getParameters` e `getExceptionTypes` pela anotação `Throws`.
- DEX carregado em tempo de execução: `dalvik.system.DexFile`, `DexClassLoader`, `InMemoryDexClassLoader`, `PathClassLoader` com caminho e `addDexPath`.
- `Class/ClassLoader.getResource(s)` devolvem `jar:file:/data/app/<pkg>/base.apk!/<entrada>`.
- Estáticos de `ExpandableListView` (posições empacotadas) e `CdmaCellLocation.convertQuartSecToDecDegrees`.
- APK de teste de reflexão em `tools/reflection-probe/`.
- Painel de debug, aberto deslizando da borda direita durante a execução (ou pela 🐞 na tela inicial ou pelo botão DEBUG do relatório de falha). Tem um resumo (APK, Activities, árvore de Views, pilhas Java, falhas, partes que faltam), o console inteiro e o log da execução anterior, com botões para copiar e enviar.
- O console é guardado em memória e em `Documents/Logs/console.log`, visível no app Arquivos. Um watchdog anota no log quando a thread principal para de responder.

### Corrigido
- O relatório "O app parou" rola dentro do cartão, então os botões continuam visíveis mesmo com pilhas longas.
- `invoke-super` despacha a partir da superclasse da classe do método chamador, mesmo quando a referência cita a própria classe (recursão infinita no `Application` do pairip).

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
