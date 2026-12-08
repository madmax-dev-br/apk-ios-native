<div align="center">

# APK Native

**Apps Android rodando no iOS. Sem emulador e sem Android: um interpretador Dalvik escrito em Swift.**

![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
![iOS](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple&logoColor=white)
![Dalvik](https://img.shields.io/badge/bytecode-Dalvik%20%2F%20DEX-3DDC84?logo=android&logoColor=white)
![Status](https://img.shields.io/badge/status-experimental-orange)
[![CI](https://github.com/madmax-dev-br/apk-ios-native/actions/workflows/ci.yml/badge.svg)](https://github.com/madmax-dev-br/apk-ios-native/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/madmax-dev-br/apk-ios-native?include_prereleases&label=release)](https://github.com/madmax-dev-br/apk-ios-native/releases/latest)

**⬇️ Download direto:** [iPhone/iPad (.ipa)](https://github.com/madmax-dev-br/apk-ios-native/releases/download/nightly/APKNative-nightly-unsigned.ipa) · [iOS Simulator (.ipa)](https://github.com/madmax-dev-br/apk-ios-native/releases/download/nightly/APKNative-nightly-simulator.ipa) · [todas as versões](https://github.com/madmax-dev-br/apk-ios-native/releases)

<img src="docs/screenshots/compose-approvals-debug.jpg" width="200" alt="App Jetpack Compose com Material 3">
<img src="docs/screenshots/example-images.jpg" width="200" alt="Grade de imagens HTTPS com Coil">
<img src="docs/screenshots/example-network.jpg" width="200" alt="Lista lida de API pública via OkHttp e HttpURLConnection">
<img src="docs/screenshots/xml-dashboard.jpg" width="200" alt="Painel em layouts XML clássicos">

<sub>APKs reais, compilados pelo Gradle, rodando no iOS Simulator: Jetpack Compose com Material 3; imagens HTTPS com Coil (rede, memória e disco); OkHttp e HttpURLConnection; layouts XML.</sub>

</div>

---

## O que é

O APK Native abre um `.apk` e executa o bytecode do app. São as mesmas classes `.dex` que rodariam num celular Android, só que dentro de um app iOS comum.

O app não é recompilado nem traduzido. O código Kotlin/Java do app, as bibliotecas que ele traz (AndroidX, Compose, OkHttp, Coil, Room...) e boa parte do próprio framework Android (`framework.dex`, do AOSP) rodam como bytecode no interpretador.

As partes que no Android dependem do sistema operacional são reescritas em Swift sobre as APIs da Apple:

| No Android | Aqui |
|---|---|
| ART / Dalvik | interpretador de registradores em Swift (`VM/`) |
| `View`, `measure`/`layout` | um peer UIKit por View, com MeasureSpecs nativos |
| Skia / `Canvas` | CoreGraphics (`CanvasView`), com composição pelo Core Animation |
| `BitmapFactory` | ImageIO, decodificado fora do lock da VM |
| Sockets (`libcore.io.Linux`) | sockets BSD do Darwin |
| Conscrypt / BoringSSL (TLS) | Network.framework e Security.framework |
| `MessageDigest`, `Mac` | CryptoKit |
| SQLite (`android.database`) | SQLite do sistema |
| ICU (`IDN`, `BreakIterator`...) | Foundation e Punycode em Swift |
| `MotionEvent`, input | toques do UIKit convertidos em `MotionEvent` |

## Compatibilidade

O projeto é testado com um catálogo de 30 APKs de teste. **28 deles abrem e funcionam sem nenhuma falha da VM.**

| Área | Exemplos que funcionam |
|---|---|
| Views clássicas | `LinearLayout`, `FrameLayout`, `ScrollView`, `RecyclerView`, `EditText`/`TextWatcher`, `CheckBox`, `Switch`, `VectorDrawable` |
| Jetpack Compose | Material 3, listas preguiçosas, diálogos, estado, Navigation Compose, `ComposeView`/`AndroidView` híbridos |
| Arquitetura | várias Activities, `Intent` com extras, `startActivityForResult`, Fragments, `NavHostFragment`, recriação com `onSaveInstanceState` |
| Concorrência | `Handler`/`Looper`, threads Java, coroutines, `ExecutorService` |
| Rede | `HttpURLConnection`, **OkHttp com HTTPS real** (TLS 1.2/1.3, ALPN), Coil com cache em disco |
| Dados | `SharedPreferences`, SQLite, Room, LMDB |
| Outros | multidex, `WebView`, MediaStore e seletores de arquivo, `Application` personalizada |

Não roda: **apps cujo núcleo é código nativo (`.so`)**, como React Native, Flutter e jogos em C++. A VM interpreta bytecode Dalvik, não código ARM.

## Arquitetura

```mermaid
flowchart TB
    subgraph APK["📦 app.apk"]
        DEX["classes*.dex"]
        RES["resources.arsc<br/>res/*.xml"]
        MAN["AndroidManifest.xml"]
    end

    subgraph Loader["Apk/ · leitura"]
        ZIP["Zip.swift<br/>DEFLATE via Compression"]
        DEXR["Dex.swift<br/>pools e code items (lazy)"]
        AXML["BinaryXML.swift<br/>XML binário e string pool"]
        ARSC["APK.swift<br/>tabela de resources"]
    end

    subgraph VMBox["VM/ · máquina virtual"]
        CL["VM.swift<br/>carregamento e resolução de classes"]
        INT["Interpreter.swift<br/>interpretador de registradores"]
        RT["Runtime.swift<br/>objetos, arrays e valores"]
        TH["Threads.swift<br/>threads reais + lock global"]
    end

    subgraph Boot["Runtime/ · classes de boot"]
        FWDEX["framework.dex<br/>android.* do AOSP"]
        LCDEX["libcore.dex<br/>java.* do OpenJDK"]
    end

    subgraph Bridges["Framework/ · pontes Swift (~280 classes)"]
        DEF["define: classe inteira em Swift"]
        OVL["overlay: troca alguns métodos<br/>de uma classe do boot DEX"]
        NAT["NativeMethods: métodos native<br/>do framework e libcore"]
    end

    subgraph Apple["APIs da Apple"]
        UIK["UIKit"]
        CG["CoreGraphics / ImageIO"]
        NW["Network.framework / Security"]
        CK["CryptoKit / SQLite / Darwin"]
    end

    UI["UI/ · AndroidHost + AView<br/>janela, status bar, gesto de voltar"]

    APK --> ZIP --> DEXR & AXML & ARSC
    DEXR --> CL
    AXML & ARSC --> Bridges
    CL --> INT
    INT <--> RT
    CL -.boot.-> Boot
    CL -.ponte.-> Bridges
    Bridges --> Apple
    Bridges <--> UI
    UI --> UIK
```

### 1. Leitura do APK (`APKNative/Apk`)

- **`Zip.swift`** lê o diretório central do ZIP e descomprime DEFLATE com o framework Compression.
- **`Dex.swift`** faz o parsing preguiçoso do DEX: os pools de strings, tipos, protos, fields e methods, e o código de um método só quando ele é chamado pela primeira vez.
- **`BinaryXML.swift`** decodifica o XML binário compilado pelo `aapt2`, usado no manifest e em `res/layout`, `res/drawable` etc.
- **`APK.swift`** lê o `resources.arsc` e resolve `@string/...`, `@dimen/...` e `@style/...` na configuração padrão.

### 2. A máquina virtual (`APKNative/VM`)

**Interpretador.** O `Interpreter.swift` é um interpretador de registradores clássico, com um `switch` sobre os opcodes Dalvik. Cada frame tem **dois bancos de registradores**:

- `p` guarda padrões de bits primitivos: int, float, long e double;
- `r` guarda referências.

O verificador do DEX garante que um registrador é sempre lido com o tipo com que foi escrito. Por isso os dois bancos nunca divergem, e o interpretador não precisa de *tagging* nem de *boxing* nos valores.

**Resolução de classes** (`VM.cls`). A ordem segue a delegação do class loader do Android:

```mermaid
flowchart LR
    Q["VM.cls: Lfoo/Bar;"] --> A{"classe do APK?<br/>(e não é plataforma)"}
    A -- sim --> APKC["carrega do DEX do app"]
    A -- não --> B{"overlay?"}
    B -- sim --> OV["carrega do boot DEX<br/>e troca métodos por Swift"]
    B -- não --> C{"define?"}
    C -- sim --> SW["classe 100% Swift"]
    C -- não --> D{"boot DEX?"}
    D -- sim --> BD["framework.dex / libcore.dex"]
    D -- não --> PH["classe fantasma:<br/>checagens de tipo funcionam,<br/>chamar falha com o nome da API"]
```

Quando uma API não está implementada, o erro diz exatamente qual método falta (`FALHA: método nativo do framework ...`). Isso transforma "o app não abre" numa lista objetiva do que implementar.

**Métodos `native`.** Os métodos `native` das classes de boot são resolvidos em `NativeMethods.lookup`, que reúne as tabelas de Posix, sockets, zip, SQLite, matrizes, texto etc. Os métodos `native` do app (JNI) caem em `JNILibraries`: algumas bibliotecas conhecidas, como LMDB, foram reescritas em Swift. Para as demais, a chamada lança um `UnsatisfiedLinkError`, que o app pode capturar, como no Android quando uma `.so` não carrega.

**Threads** (`Threads.swift`):

- Cada `java.lang.Thread` é uma thread real do iOS, sob um **lock global da VM**, no mesmo estilo do GIL do CPython. Só uma thread executa bytecode por vez.
- I/O bloqueante, `LockSupport.park`, `Thread.sleep`, `Object.wait` e a decodificação de imagens **liberam o lock**. Assim, rede, disco e decodificação rodam em paralelo de verdade, em vários núcleos.
- `synchronized`, `wait`/`notify` e `java.util.concurrent` funcionam com a semântica do Java. Coroutines e `ExecutorService` rodam sem mudanças.

### 3. Classes de boot (`APKNative/Runtime`)

O app espera encontrar o framework Android e a biblioteca padrão Java. Em vez de reescrever tudo, o APK Native carrega bytecode real:

- **`framework.dex`**: classes `android.*` compiladas do AOSP. `View`, `TextView`, `Handler`, `Bundle`, `Intent` e milhares de outras rodam como bytecode original.
- **`libcore.dex`**: classes `java.*` e `javax.*` compiladas das fontes do OpenJDK 21 (lista em `tools/libcore-sources.txt`, gerado por `tools/build-libcore.sh`).

### 4. Pontes Swift (`APKNative/Framework`)

As pontes ficam onde o bytecode original não pode ir: chamadas ao sistema, desenho, rede e crypto. Elas são declaradas em uma DSL Swift pequena:

```swift
// Classe inteira em Swift: java.net.IDN (no Android vem do ICU)
fw.define("Ljava/net/IDN;") { d in
    d.statics = [("ALLOW_UNASSIGNED", "I"), ("USE_STD3_ASCII_RULES", "I")]
    d.s("toASCII(Ljava/lang/String;)Ljava/lang/String;") { vm, a in
        vm.jstr(Idn.toASCII(vm.str(a[0])!)!)
    }
}

// Overlay: a classe vem do framework.dex, só alguns métodos viram Swift
fw.overlay("Ljava/security/MessageDigest;") { d in
    d.s("getInstance(Ljava/lang/String;)Ljava/security/MessageDigest;") { vm, a in
        /* SHA-256 etc. via CryptoKit */
    }
}
```

- `define` cria uma classe Java implementada em Swift. Ela pode ter campos, estáticos, interfaces e um `peer`, um objeto Swift associado a cada instância.
- `overlay` mantém o bytecode original da classe e substitui só os métodos que tocam o sistema.

### 5. Interface (`APKNative/UI` + `Framework/Canvas2D.swift`)

```mermaid
flowchart LR
    T["toque UIKit"] --> ME["MotionEvent"] --> DT["View.dispatchTouchEvent<br/>(bytecode do app)"] --> PC["performClick → OnClickListener"]
    V["android.view.View"] -. peer .-> AV["AView (UIView)"]
    AV --> M["measure/layout nativos<br/>com MeasureSpec"]
    CV["View.onDraw(Canvas)"] --> CGV["CanvasView<br/>CoreGraphics"] --> CA["Core Animation<br/>composição na GPU"]
```

- **`AndroidHost`** é o "aparelho" virtual. Ele cuida da status bar, da janela da Activity do topo e do gesto de voltar. Toda entrada em código Java (ciclo de vida, toques, mensagens do `Handler`) passa por `dispatch`, no lock da VM.
- **Views clássicas**: cada `android.view.View` tem um peer `AView`. O measure/layout é feito em Swift com as mesmas regras de `MeasureSpec` (`EXACTLY`, `AT_MOST`, `UNSPECIFIED`). 1 dp equivale a 1 pt, numa tela de aproximadamente 402 dp.
- **Canvas** (incluindo todo o Jetpack Compose): `Canvas`, `Paint`, `Path` e `Bitmap` desenham em um `CanvasView` com CoreGraphics. A rasterização roda na CPU, de forma assíncrona (`drawsAsynchronously`). A composição das camadas fica com o Core Animation, na GPU.
- **Toques**: o UIKit gera `MotionEvent`s que passam pelo `dispatchTouchEvent` do próprio app. Cliques, rolagem e gestos do Compose seguem o caminho do Android, sem atalhos.

### 6. Rede e HTTPS

```mermaid
flowchart LR
    OK["OkHttp / HttpURLConnection<br/>(bytecode)"] --> S["java.net.Socket<br/>(libcore)"]
    S --> SK["Sockets.swift<br/>socket/connect/poll/recv/send"] --> BSD["sockets BSD"]
    OK --> TLS["SSLSocketFactory"] --> TS["Tls.swift<br/>TlsSocket (SSLSocket)"] --> NWC["NWConnection<br/>TLS 1.2/1.3 + ALPN"]
    TS --> TM["TrustManager do app<br/>ou avaliação SecTrust do iOS"]
```

- **TCP**: os `native` de `libcore.io.Linux` (`socket`, `connect`, `poll`, `recvfrom`, `sendto`...) são implementados sobre sockets BSD.
- **TLS**: o `Tls.swift` implementa um provedor JSSE (`SSLContext`, `SSLSocket`, `TrustManagerFactory`, `SSLSession`) em cima do Network.framework. O handshake, a ALPN e a cadeia de certificados vêm do iOS. A decisão de confiança é tomada na thread Java: pelo `TrustManager` do app, se houver, ou pela avaliação do iOS.
- **Crypto**: `MessageDigest` (MD5, SHA-1, SHA-2) e `Mac` (HMAC) usam o CryptoKit.

## Estrutura

```
APKNative/
├── APKNativeApp.swift      # app SwiftUI: lista de APKs, abrir arquivo, argumentos de linha de comando
├── Apk/                    # ZIP, DEX, XML binário, resources.arsc
├── VM/                     # interpretador, objetos, carregamento de classes, threads
├── Framework/              # ~60 arquivos de pontes Swift (android.*, java.*, natives)
├── UI/                     # host do "aparelho" Android e Views → UIKit
├── Runtime/                # framework.dex, libcore.dex, resources android:
└── Examples/               # APKs pequenos incluídos no app
tools/
├── run-sim.sh              # build + instala + abre um APK no Simulator, mostrando o log da VM
├── run-catalog.sh          # roda um catálogo inteiro de APKs e conta as falhas
├── build-release.sh        # gera as .ipa (iPhone sem assinatura e Simulator) em dist/
├── build-libcore.sh        # recompila libcore.dex a partir do OpenJDK
└── make-framework-res.py   # gera a tabela de resources android:
```

Ao todo são cerca de **20 mil linhas de Swift**, sem dependências externas.

## Instalando

Links diretos para o build mais recente de `main`, sem zip:

- 📱 **iPhone/iPad**: [APKNative-nightly-unsigned.ipa](https://github.com/madmax-dev-br/apk-ios-native/releases/download/nightly/APKNative-nightly-unsigned.ipa)
- 💻 **iOS Simulator**: [APKNative-nightly-simulator.ipa](https://github.com/madmax-dev-br/apk-ios-native/releases/download/nightly/APKNative-nightly-simulator.ipa)

As versões estáveis ficam em [Releases](https://github.com/madmax-dev-br/apk-ios-native/releases/latest). Cada release traz:

| Arquivo | Para |
|---|---|
| `APKNative-<versão>-unsigned.ipa` | **iPhone/iPad** (iOS 17+). Vem sem assinatura: instale com [AltStore](https://altstore.io), [SideStore](https://sidestore.io) ou [Sideloadly](https://sideloadly.io) usando seu Apple ID, ou assine com seu certificado de desenvolvedor. |
| `APKNative-<versão>-simulator.ipa` | **iOS Simulator** no Mac (arm64 e x86_64). |
| `SHA256SUMS.txt` | checksums para conferir os arquivos (`shasum -a 256 -c SHA256SUMS.txt`). |

No Simulator:

```bash
xcrun simctl install booted APKNative-0.1.0-simulator.ipa
xcrun simctl launch booted dev.madmax.apknative
```

Dentro do app, toque em **+** para abrir qualquer `.apk`, ou escolha um dos exemplos.

### Depurando no aparelho

Se um app ficar em tela branca ou travar, **deslize a partir da borda direita da tela**. Isso abre o painel de debug:

- **Resumo**: versão e aparelho, o APK e a Activity de entrada, a pilha de Activities, a árvore de Views com as posições, as pilhas Java das threads, as falhas e exceções, as partes do Android que faltam e as últimas linhas do console.
- **Console**: o log inteiro da execução (`[vm]`, `System.out`, `android.util.Log`).
- **Anterior**: o log da execução passada, útil quando o app travou e foi fechado.

Os botões **Copiar** e **Enviar** (AirDrop, Arquivos, Mensagens…) levam o texto da aba aberta. O mesmo painel abre pela 🐞 na tela inicial e pelo botão **DEBUG** do relatório de falha. O log também fica salvo em *Arquivos › No meu iPhone › APK Native › Logs* (`console.log` e `console-anterior.log`). Se a tela principal parar de responder por mais de 5 s, o log registra uma linha `[watchdog]`. A chave **Mostrar limites do layout** desenha o contorno de cada View por cima do app, para ver onde cada uma ficou (ou se ficou fora da tela).

## Rodando a partir do código

Requisitos: macOS com Xcode e um iOS Simulator.

```bash
git clone https://github.com/madmax-dev-br/apk-ios-native.git
cd apk-ios-native
open APKNative.xcodeproj      # ⌘R, e escolha um exemplo na lista
```

Pela linha de comando, com o log da VM no terminal:

```bash
tools/run-sim.sh counter.apk                 # um dos exemplos incluídos
tools/run-sim.sh /caminho/absoluto/app.apk   # qualquer APK do Mac (no Simulator)
```

| Variável | Efeito |
|---|---|
| `SIM_UDID` | usa um simulador específico (padrão: o que estiver ligado) |
| `DUMP=1` | imprime a árvore de Views e traces de layout e texto |
| `CALLS=<trecho>` | imprime as chamadas a classes cujo nome contém o trecho |
| `STACKS=1` | imprime a pilha Java quando o app tenta carregar uma `.so` |

No app, também dá para abrir um `.apk` pelo seletor de arquivos.

## Pipeline e releases

```mermaid
flowchart LR
    P["push / PR"] --> CI["CI · xcode-27<br/>tools/build-release.sh"] --> ART["artefatos do build<br/>(14 dias)"]
    CI -- "push em main" --> N["release nightly<br/>.ipa com link fixo"]
    T["git tag v1.2.3<br/>git push --tags"] --> R["Release · xcode-27<br/>tools/build-release.sh v1.2.3"] --> GH["GitHub Release<br/>.ipa (iPhone e Simulator) + SHA256SUMS<br/>notas do CHANGELOG.md"]
```

- **CI** (`.github/workflows/ci.yml`): todo push e PR compila o app para iPhone e para o Simulator, em Release e sem assinatura. Os arquivos ficam como artefatos da execução. Num push em `main`, as `.ipa` também vão para a release **nightly**, com links fixos para download direto, sem zip.
- **Release** (`.github/workflows/release.yml`): uma tag `vX.Y.Z` gera os artefatos e publica a release com as notas da seção correspondente do `CHANGELOG.md`. Tags com sufixo (`-beta.1`, `-rc.1`) saem como *pre-release*. Também dá para disparar pela aba Actions, informando a tag.
- **Localmente**: `tools/build-release.sh [versão]` gera exatamente os mesmos arquivos em `dist/`.

Para lançar uma versão:

1. Mova o que está em `## [Não lançado]` no `CHANGELOG.md` para uma nova seção `## [X.Y.Z] - AAAA-MM-DD` e faça o commit.
2. Crie e envie a tag:

   ```bash
   git tag -a vX.Y.Z -m "APK Native X.Y.Z" && git push origin vX.Y.Z
   ```

O número de build (`CFBundleVersion`) é a contagem de commits, e a versão (`CFBundleShortVersionString`) vem da tag.

## Limitações

- **Sem código nativo**: bibliotecas `.so` (NDK) não rodam. Isso exclui React Native, Flutter, Unity e boa parte dos jogos.
- **Desempenho**: é um interpretador, sem JIT. Apps comuns respondem bem, mas código muito pesado em CPU fica bem mais lento que no ART.
- **Um núcleo para bytecode**: por causa do lock global, a execução de bytecode é serial, enquanto I/O e decodificação rodam em paralelo.
- **Cobertura da API**: o framework Android é enorme. APIs ainda não implementadas falham com uma mensagem que diz qual método falta.
- **Sem Google Play Services**, sem `SSLEngine` e sem `Cipher` (AES) por enquanto.

## Licenças

Veja [NOTICE](NOTICE). `framework.dex` e os resources derivam do AOSP (Apache 2.0). `libcore.dex` é compilado do OpenJDK (GPLv2 com Classpath Exception).
