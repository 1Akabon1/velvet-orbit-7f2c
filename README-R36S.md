# Dusklight R36S — v6: buffers sob demanda (NÃO compilado ainda)

## 1. Divergência código × binário: resolvida
O binário vem de **`bmdhacks/dusklight` `main` @ `29d99b8`** + **`bmdhacks/aurora` `main` @ `3fbacee`** (não da `gles-backend`).
Provas: `res/` do pacote é idêntico ao dessa árvore; `IndexBufferSize` = 2 MiB (só a `main` tem); e o libmali reportou
**90 MiB de Buffer** logo após criar o contexto, exatamente o que o código aloca (2×[5+24+2] MiB de anéis + 24+4 MiB de caches).
Um commit de diferença (`3fbacee` só mexe em libstdc++/OSTime) não afeta memória. O `patch` anterior (v2, base `gles-backend`) foi descartado.

## 2. De onde vêm os ~169 MiB de Mali (libmali `mem_profile`, snapshot de pico)
| Canal | MiB | |
|---|---|---|
| **Buffer** | **114,0** | 90 MiB fixos (anéis + caches) + **um 24 MiB extra que aparece e some** |
| Texture | 28,4 | texturas + render targets: **só 17%** |
| Default Heap / Framepool / Unnamed | 8,2 / 7,9 / 6,3 | Framepool oscila 0–8 MiB |
| GPU Program, CPOM, resto | ~4 | |
Texturas e render targets **não** são o problema; buffers são 2/3.
**Oscilação:** o 4º buffer de 24 MiB (+24 MiB) bate com o `glBufferSubData` no cache nativo de vértices (24 MiB, não
persistente): drivers Mali costumam "renomear" um buffer em uso, criando uma cópia temporária. **Hipótese, não provada.**

## 3. A mudança (patch `patches/r36s/0001-aurora-grow-on-demand-rings.patch`)
Anéis e caches **começam pequenos e crescem sob demanda** até os tetos originais; nunca encolhem (sem oscilação).
| Buffer (×2 slots nos anéis) | antes | inicial | teto |
|---|---|---|---|
| uniform | 24 MiB | 4 | 24 |
| vertex / index | 5 / 2 | 2 / 1 | 5 / 2 |
| cache nativo vértices / índices | 24 / 4 | 8 / 1 | 24 / 4 |
- **Anéis:** no worker, antes de enviar os dados de um frame, se `hw` > tamanho do anel, cria-se um anel maior, o frame inteiro
  `[0,hw)` é reenviado da cópia na CPU, e o antigo é só destruído **depois do fence do slot** (draws já enviados ainda o leem).
  Sem corte de dados e sem draw pulado. Os buffers de gravação na CPU mantêm o teto (nenhum realloc).
- **Caches nativos:** ao esgotar, o reset que já existia agora também **dobra** o buffer que acabou (cache vazio: custo extra zero).
  O upload passou a procurar o buffer na hora de executar no worker (FIFO após a recriação), não a capturá-lo.
- `AURORA_FULL_RINGS=1` (em `tuning.conf`) volta ao tamanho cheio.
- **Economia esperada:** Buffer 90 → ~23 MiB (−67 MiB); pico de ~169 para ~100 MiB de Mali **se** os frames usarem pouco.
  Se uma cena exigir mais, o buffer cresce (e a memória volta). Não sei o uso real; o log mostra cada crescimento (`[ring] ... grew`).
- **Custo possível:** cada crescimento recria um buffer (hitch único); o cache nativo pode resetar até 2 vezes a mais no início.

## 4. Corrigido nesta rodada
- **Meu `package.sh` anterior rodava `strip` no binário. O `CMakeLists.txt` do projeto avisa que isso quebra o `PT_PHDR` e o binário
  não carrega nos kernels de fabricante.** Agora empacota `dusklight.ship` (alvo `dusklight-ship`, já strip + manifesto) sem tocá-lo,
  com gate 4 (`PT_PHDR offset == vaddr`; passa no seu binário que funciona).
- A receita de build agora é a dos mantenedores (`build.sh`/`CLAUDE.md`): **Debian Bullseye arm64, clang-19, `DUSK_ENABLE_CODE_MODS=ON`,
  SDL3 vendor, rustup**, no lugar do meu palpite (Ubuntu 20.04 + gcc-12).

## 5. Validação — o que foi e o que NÃO foi feito
Feito: patch aplica limpo no aurora `3fbacee`; `g++ -fsyntax-only` sem diagnóstico novo; **`common.cpp` compilado para aarch64
(`-mcpu=cortex-a53 -O2`) → objeto ELF aarch64**; teste unitário da política de crescimento (`grown_capacity`); `package.sh` testado com o seu binário.
**NÃO feito: o binário completo.** Neste ambiente o CMake para aarch64 falha ao baixar o freetype de `files.twilitrealm.dev` (host bloqueado),
não há sysroot arm64, só 1 CPU e comandos de 300 s para ~1.350 TUs. **Não testei nada em execução** (nem na Mali).
Não verificado: `apt.llvm.org` servir clang-19 para bullseye arm64; a fila FIFO do worker na recriação do cache sob carga real.

## 6. Como gerar e testar
1. Fork **público** de `bmdhacks/dusklight` **branch `main`**; copie `patches/ ci/ packaging/ .github/` para a raiz; branch `r36s-lowmem`; push.
2. Actions → artefato `dusklight-r36s-portmaster` (gates: aarch64, glibc ≤ 2.31, símbolos SDL, PT_PHDR). Se o build falhar, me mande o log.
3. R36S: backup de `ports/dusklight` e `Dusklight.sh`; extraia `dusklight.zip` em `ports/` preservando `assets/` e `runtime/`.
4. Jogue 5+ min passando pela intro. **Sucesso:** sem `Killed`; `gpumem.txt` com o 1º valor ≲ 12 mil páginas (antes ~25 mil = 99 MiB);
   `log.txt` com `[ring] grow-on-demand rings: ...` e, se houver, linhas `grew`.
5. Falhou? Envie `gpumem.txt`, `memlog.txt`, `oom-dmesg.txt`, `log.txt`; teste `AURORA_FULL_RINGS=1` para comparar.
