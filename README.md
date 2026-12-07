# APK Native

Um interpretador de bytecode Dalvik escrito em Swift, que abre APKs Android e roda os apps no iOS (Simulator) usando UIKit, CoreGraphics e Network.framework no lugar do runtime Android.

## Como funciona

- `APKNative/Apk`: leitura do APK (zip, DEX, AndroidManifest e resources binários).
- `APKNative/VM`: o interpretador Dalvik. Threads Java são threads reais do sistema, com um lock global da VM; I/O bloqueante, `park` e `sleep` liberam esse lock.
- `APKNative/Framework`: pontes Swift para classes do framework Android e do libcore (views, canvas, bitmaps, sockets, TLS, crypto...).
- `APKNative/UI`: as Views clássicas viram views UIKit, e o desenho em Canvas é feito com CoreGraphics.
- `APKNative/Runtime`: os DEX de boot (`framework.dex`, `libcore.dex`) e a tabela de resources `android:`.
- `APKNative/Examples`: APKs de teste pequenos.

## Rodando

Requer Xcode e um iOS Simulator ligado.

```bash
tools/run-sim.sh counter.apk
```

Para usar um simulador específico, defina `SIM_UDID`. `tools/run-catalog.sh` abre em sequência os APKs de um catálogo de fixtures (`FIXTURES=<pasta com catalog.json>`).

Para recompilar `libcore.dex` a partir das fontes do OpenJDK, use `tools/build-libcore.sh`. Ele precisa de um JDK com `lib/src.zip` e do `d8` do Android build-tools.

## Limitações

- Apps com engines nativas (`.so`: React Native, Flutter, Conscrypt etc.) não rodam.
- Não há Metal/GPU no desenho de Canvas: a rasterização é CPU (CoreGraphics), e a composição é feita pelo Core Animation.

Veja [NOTICE](NOTICE) para as licenças de terceiros.
