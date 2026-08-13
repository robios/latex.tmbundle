# LaTeX バンドル全面モダン化 — L1 全数実査と実施計画

**状態:** L1(全数実査)・L2(Ruby 正規化と実バグ修正)完了。L3 以降は未着手。
**調査日:** 2026-07-29
**調査環境:** macOS 15 (Darwin 24.6.0), arm64, `/usr/bin/ruby` 2.6.10, `/usr/bin/perl` 5.34, `/usr/bin/python3` 3.9.6 (CLT), BasicTeX (`/Library/TeX/texbin`)
**関連文書:** `../textmate/BUNDLE_RUNTIME_MODERNIZATION_DESIGN.md`(アプリ側の基盤整備。フェーズ5 = 本プロジェクト)

---

## 1. 背景と前提

TextMate 側のバンドル実行環境モダン化(plist シム、`ruby18` 互換シム、共通 resolver、Bundle Support のアプリ内蔵)は完了済み。本バンドルは `github.com/robios/latex.tmbundle` として upstream からフォーク済みで、**upstream の最新コミット(90d3383, 2024-01-07)に追従した上で 4 コミット先行**している:

- `1e37caa` Create Table の初期値キー修正(ゲート修正)
- `97f1e6d` Set Master File を共有ファイルパネルへ(ゲート修正)
- `6be550a` latex_watch のダイアログを `$DIALOG` へ(ゲート修正)
- `6937eec` vendored unf ライブラリの削除(x86_64 バイナリ `unf_ext.bundle` の除去 — 期限付き項目は解消済み)

嬉しい誤算として、upstream は「半分モダン化済み」だった: `Tests/` 一式、tox.ini、テスト用 Makefile、GitHub Actions CI、言語別の `Support/lib/{Ruby,Python,Perl,Bash,JavaScript}` 構造を既に持ち、Python は py3 移行済みでバンドル内 resolver(`Support/bin/python`)まである。本プロジェクトは「ゼロから構築」ではなく**「復活と完成」**である。

> **実査の方法:** `.tmCommand` / `.plist` は python3 `plistlib` で全展開してコマンド本文を抽出した(REXML は keyEquivalent に含まれる生 ESC 文字で落ちる)。抽出した本文 50 件は scratchpad に保存して静的検査にかけた。

---

## 2. L1 実査結果

### 2.1 コマンド全数の分類(Commands 47 + DragCommands 3 = 50、ほか Macros 3)

| インタープリタ | 件数 | 備考 |
|---|---|---|
| `#!/usr/bin/env ruby18` | **24** | Commands 21 + DragCommands 3(Include File / Image / Code Listing)|
| `#!/usr/bin/ruby` / `#!/usr/bin/env ruby` | 5 | upstream が正規化済み(Convert Symbols in Word, Open Master File, Reformat, Show Label as Tool Tip, Show Outline)|
| `#!/bin/bash` / `#!/usr/bin/env bash` | 15 | texmate.py・toggle_style.rb 等への薄いラッパー |
| シェバンなし(bash プリアンブル経路) | 5 | BibDesk completion, Edit Config File, Insert environment closers, configure, Jump to Current Line in Viewer |
| バンドル内 python resolver | 1 | Lines to List Environment(`env -S "${TM_BUNDLE_SUPPORT}/bin/python"`)|

前セッションのメモの「ruby18 は 13 コマンド」は**過少で、実数は 24 + Support 側 1(`toggle_style.rb`)+ 本文中呼び出し 1(Insert environment closers → `checknest.rb`)**。TextMate 側設計書の「LaTeX 25」と整合する。

シェバンのフラグは `toggle_style.rb` の `-s` のみ(`-K` / `-r` は皆無)。`-s` は現行 Ruby にも存在するため無害。

### 2.2 ruby18 系 24 件の静的検査 — 全て素通し

- **ruby 2.6 `-c` 構文チェック: 全件 OK**(1.8 専用の `when x:` 等は皆無)
- **削除済み stdlib(jcode / iconv / ftools / parsedate 等)への require: 0 件**
- **1.8 専用 API(`String#each` / `jlength` / `nitems` / `$KCODE` 等)の残渣: 0 件**
- 24 件中 14 件は Support ライブラリへ委譲する 8 行前後の定型(`require` + 関数呼び出し 1 つ)

つまり **L2 の「シェバン正規化」は 26 箇所の機械的置換で、コード修正を要する非互換は下記 2.3 の 3 件に集中する**。

### 2.3 発見した実バグ: バイト索引 × 文字スライスの食い違い(3 コマンド)

`TM_LINE_INDEX` は**バイト索引**である。根拠は TextMate 本体:

- `Frameworks/editor/src/editor.cc:1466` — `TM_LINE_INDEX = pos.column`
- `Frameworks/buffer/src/buffer.h:119` — `convert(i)` は `i - begin(line)`、すなわち UTF-8 バッファのバイトオフセット

一方、コマンド環境には `Default.tmProperties:13` で `LC_CTYPE = en_US.UTF-8` が入るため、ruby 2.6 の `STDIN.read` は UTF-8 文字列を返し、`[n]` / `.{n}` は**文字**を数える。ruby 1.8(バイト文字列)では一致していた両者が、シム切替(= 現行環境)以降、**キャレットより前に非 ASCII がある行で必ずずれる**。日本語 LaTeX 文書では常用経路である。該当:

| コマンド | 該当箇所 | 修正方針 |
|---|---|---|
| Toggle Starred | `line[0..col-1]` / `line[col..-1]`(col = TM_LINE_INDEX) | `byteslice` へ(1.8 のバイト意味論の忠実な移植) |
| Change Current | `lines[l-1].sub!(/^(.{#{c}})/, ...)`(c = TM_LINE_INDEX − TM_INPUT_START_LINE_INDEX) | バイトで切ってから正規表現を通す |
| Add Column | `data[l].slice(/^.{#{c}}/).scan("&")`(c = TM_LINE_INDEX) | 同上 |

なお Insert Item Based on Current Environment は `TM_COLUMN_NUMBER`(タブ展開後の**表示桁**、`visual_distance`)を文字index に使っており、これは 1.8 時代からタブ入り行でずれる**既存のクセ**(リグレッションではない)。L2 で同時に直すかは任意。

### 2.4 第2の Rosetta 依存を発見: `Support/bin/check_open`(x86_64 専用)

`unf_ext.bundle` に続くネイティブバイナリの残り。**Mach-O x86_64 のみ**で、macOS 28.0 の Rosetta 廃止で停止する。

- 用途: PDF ビューア(Skim / TeXShop 等)の起動有無と文書が開かれているかを Apple Events で高速判定
- 呼び出し元: `texmate.py:558`(view 時)と `latex_watch.pl`(ping ×2)
- **ソース同梱(`Support/src/check_open.c`)で、現行 SDK でそのまま universal ビルド成功・動作確認済み**(deprecated 警告のみ。`clang -arch arm64 -arch x86_64 -framework Carbon`、Finder 相手に exit 0 を実測)

→ L2 でリビルドして差し替えるだけ。使用 API(Carbon Process Manager / AEBuildAppleEvent)は deprecated だが 64bit で現存する。将来消えた場合の代替は `NSRunningApplication` + osascript だが、現時点では不要。

### 2.5 Support 資産の状態 — Ruby / Perl / Python とも実質モダン化済み

| 資産 | 規模 | 状態 |
|---|---|---|
| `lib/Ruby` 9 ファイル | 2,395 行 | **全ファイルが ruby 2.6 `-c` OK かつ実 require 成功**(TM 環境変数を与えて 1 本ずつロード実測)。1.8 専用 API の残渣なし。`latex.rb` / `clean.rb` は既に `#!/usr/bin/ruby` のコマンド・CI から常用されており実績あり |
| `bin/*.rb` 4 本 | — | `clean.rb` / `citekey_completion.rb` / `label_completion.rb` は upstream が正規化済み。**残るは `toggle_style.rb`(`ruby18 -s`)のみ** — Bold / Italic / Typewriter / Underline / Verb / Small Caps の 6 コマンドが共用 |
| `bin/*.py` + `lib/Python` | 約 4,000 行 | py3 移行済み + `bin/python` resolver。作業なし |
| `bin/latex_watch.pl` (1,088 行) / `latextidy.pl` (291) / `lib/Perl` | — | system perl 5.34 で `-c` 全て OK、**`Tests/Perl/latex.t` は現環境でパス(8/8)**。CocoaDialog 依存は除去済み(`6be550a`) |
| `lib/JavaScript` / `lib/Bash` / nibs / config | — | JS は HTML 出力用資産。`watch_document.sh` は `$DIALOG` 移行済み。nibs 3 つ($DIALOG v1 経路)はアプリ側検証済みのシム経路。`config/latex.config` は OpenStep plist だが `configuration.rb` → plist シム → plutil 正規化で解決済み(Create Table 実走で検証済みの経路) |

`require 'pp'` のデバッグ残渣が Add Column / Remove Column にある(コメントアウトされた `pp` 用)。L2 で除去。

### 2.6 テスト基盤の現状 — 存在するが 4 箇所腐っている

**ある物:** Prysk(General: grammar.t + latex_watch.t / Python: 17 本 / Ruby: clean 2 本)、Tests/Perl(パス実績あり)、rubydoctest マーカー入り Ruby 7 ファイル、TeX fixture 25 本、Log fixture 11 本、tox.ini、Makefile、GitHub Actions。

**腐っている物:**

1. **`Tests/bin/cramtests.sh` が `Tests/Cram/Python` を探すが、実体は `Tests/Prysk/Python`**(cram → prysk 改名時の取り残し)。tox 経由の Python コマンドテストは現状 no-op
2. **tox.ini が py27 + py37 + nose + cram 前提。** nose は py3.9 で死亡、py27 は存在しない。`nosetests.sh`(doctest 実行)も同罪
3. **`Makefile` と `Tests/lib/setup_cram.sh` の `TM_SUPPORT_PATH` が `Managed/Bundles` を指す。** Bundle Support はアプリ内蔵に移行済みなので、`/Applications/TextMate.app/Contents/SharedSupport/Bundles/...` へ向け直しが要る(Managed 残骸は eclipse された旧版)
4. **`setup_cram.sh` の文法一覧が SQL / R など廃止済みバンドルの Syntaxes を参照。** grammar.t はフォーク環境では今のまま動かない。また CI は grammar.t のために **textmate 本体を毎回フルビルドして gtm を作る**(重い。ローカルには `../textmate` のビルドがあるので流用可能)

**ローカル環境の欠品(L3 で導入要):** prysk / tox / latexmk / biber / chktex / texdoc / gtm / Skim / rubocop / rubydoctest / perlcritic / flake8 が全て不在。TeX は BasicTeX(pdflatex / xelatex / lualatex はあり)。前セッションで prysk が動いたのは一時 venv と思われ、現存しない。

### 2.7 現行 CI の実態

`.github/workflows/test.yaml` は upstream の全部入り(Skim + BasicTeX + tlmgr 17 パッケージ + pyobjc + textmate フルビルド)を定義しつつ、**実行するのは最後の 1 ステップ(Prysk clean テスト)だけ**。フォークの CI として再設計が要る(L3)。

---

## 3. L2 — Ruby 正規化と実バグ修正

**完了(2026-07-29、4 コミット)。** 完了条件は両方達成: `grep -r ruby18` は 0 件、日本語フィクスチャで対象コマンドの実走パス。

- `73ece65` シェバン正規化 26 箇所(下記 1)
- `5b09640` バイト/文字修正(下記 2)— **Remove Column も同一パターンと判明し対象は 4 コマンド**。検証は旧本文との突き合わせ実走: 日本語ケースで旧は「Add Column 列誤認 / Remove Column 無反応 / Change Current の $0 消失 / Toggle Starred 右ドリフト」を再現し、新は ASCII 等価の挙動。ASCII リグレッションなし(Change Current の配置修正を除く — 旧はエスケープ済み文字列に文字数で挿入していたため、キャレット前に `\` がある行では ASCII でも 1 文字ずれていた。生行をバイトで割ってから断片ごとにエスケープする形に修正)
- `98a4346` check_open universal リビルド + Makefile ルール(実行確認: 起動中 exit 0 / 非起動 exit 1)
- `1197e0e` 死んだ require の除去(pp に加え、Add / Remove Column の escape.rb も未使用と判明し除去)

当初の作業リスト:

1. **シェバン正規化(機械的、26 箇所):** コマンド 24 件の `ruby18` → `ruby`、`toggle_style.rb` の `ruby18 -s` → `ruby -s`、Insert environment closers 本文中の `ruby18 --` → `ruby --`。互換シムは残るので順序制約はない(正規化はシム依存を減らす方向の作業)
2. **バイト/文字修正(§2.3 の 3 件):** `byteslice` ベースで 1.8 のバイト意味論を忠実移植。**検証は日本語行での実走** — 「あいう\begin{align}…」のような行でキャレット位置の分割が正しいことを、修正前(現行シム環境で再現するはず)と修正後で突き合わせる
3. **`check_open` の universal リビルド:** `clang -arch arm64 -arch x86_64 -framework Carbon -o Support/bin/check_open Support/src/check_open.c`。ビルド手順を Makefile にルール化し、`file` 出力と Skim 相手の実走を確認
4. **掃除:** Add / Remove Column の `require 'pp'` 除去
5. **(任意)Insert Item の TM_COLUMN_NUMBER のクセ:** 既存バグにつき必須ではない。直すなら TM_LINE_INDEX + byteslice への置換が正道

完了条件: バンドル内から `ruby18` の文字列が消えること(`grep -r` で 0 件)、および 3 コマンドの日本語実走パス。

## 4. L3 — テスト基盤の復活

判断を伴う項目(→ は現時点の推奨):

1. **cram/tox/nose の去就** → tox と nose は廃止し、(a) Python doctest は `python3 -m doctest` 直叩きか pytest、(b) コマンドテストは Prysk に一本化。`cramtests.sh` は Prysk パスに直すか削除
2. **rubydoctest の去就** → gem としては 2010 年代で停止。マーカーが 7 ファイルにあり資産価値はあるので、(a) 古 gem をそのまま入れて延命 or (b) 簡易ランナー自作 or (c) minitest へ移植。実測してから決める
3. **パス修正(機械的):** Makefile / setup_cram.sh の `TM_SUPPORT_PATH` をアプリ内蔵(`SharedSupport`)へ。文法一覧から廃止バンドル(SQL / R 等)を落とすか、必要文法を Tests へ vendor
4. **ローカル実行環境:** prysk(venv)、`tlmgr install latexmk biber texdoc chktex`(sudo 要 — ユーザー実行)、Skim(要導入判断)、gtm は `../textmate` のビルド成果物を流用
5. **CI 再設計:** フォークの現実に合わせ、(a) 常時走る軽量ジョブ(構文チェック + Prysk clean + Perl)と (b) TeX 入りの重いジョブ(手動 or 週次)に分離。gtm のフルビルドはキャッシュ化 or grammar.t を重いジョブへ

## 5. L4 — ドキュメント(Markdown フォーク規約)

ARCHITECTURE.md(コマンド → Support の委譲構造、texmate.py 中心の Python 系、latex_watch の Perl 系、設定系の plist 経路)、FORKING.md(upstream 追従の流儀: remote `upstream`、master に修正を積む)、UPSTREAMS.md(vendored 物: YAML::Tiny、check_open.c の出自)。Markdown.tmbundle の同名文書の体裁に合わせる。

## 6. ライブプレビュー(M3)— LaTeX → HTML 変換器

**実装完了(2026-08-13)。** Markdown プレビュー枠を再利用する「近似」ライブプレビューのバンドル側実装。権威ある設計は `../textmate/Internal Docs/LATEX_PREVIEW_DESIGN.md` の **§3**(共通フラグメント契約は §1、アプリ側の起動仕様は §2.3)であり、本書はその存在を記録するに留める。

- `Support/lib/latex_to_html.rb` — IO も ENV 参照も持たない純変換器。行指向 1 パス + ブロックスタックで、TeX エンジンではない(マクロ展開・カウンタ・相互参照・BibTeX・`\input` 展開・TikZ は明示的な非目標)。数式は `data-tm-math` 要素として切り出してアプリ側の KaTeX に渡し、プリアンブルの単純な `\newcommand` は HTML 安全 JSON のマクロ表として転送する。未知の構文は消さずに淡色の inert 出力へ落とす
- `Support/bin/latex_preview.rb` — 引数なしの stdin → stdout ラッパー(診断は stderr、フラグメントを出せる限り exit 0)
- `Preferences/Live Preview.tmPreferences` — scope `text.tex.latex` に `previewCommand` を宣言
- `Tests/Ruby/test_latex_to_html.rb`(minitest 72 本)+ ゴールデン `Tests/Ruby/fixtures/showcase.html`、フィクスチャ `Tests/TeX/showcase.tex`、`Tests/Prysk/Ruby/latex_preview/`、Makefile の `rubytests` ターゲット

**依存:** 実際にペインが動くのは**アプリ側 M2(`previewCommand` 機構)の出荷後**。未出荷の現時点では宣言が無視されるだけで既存動作に影響はない。性能は 5,084 行の実文書で 24 ms(目標は 100 ms 未満)。Prysk テストはローカルに prysk が無いため未実行(§4-4 の環境整備後に検証)。

## 7. 未決事項

- rubydoctest の去就(§4-2。実測後に決定)
- Skim をローカルに入れるか(Prysk Python 系 17 本中 view 系はビューア前提。CI では導入済みが前提だった)
- grammar.t の扱い(gtm 依存。ローカルは `../textmate` 流用で足りるが、CI に載せるかはコスト次第)
- Insert Item の TM_COLUMN_NUMBER(§3-5。既存クセをどこまで直すか)
