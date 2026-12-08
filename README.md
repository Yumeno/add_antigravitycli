# add_antigravitycli

Claude CodeまたはCodexからAntigravity CLIへ質問、レビュー、実装委任を行うためのAgent Skillsです。

> Agent Skills to delegate questions, code reviews, and implementation tasks to Google Antigravity CLI (`agy`) from Claude Code or Codex CLI. Documentation is in Japanese.

## 提供するスキル

| スキル | 用途 |
|---|---|
| `ask-antigravity` | コンテキストなしの質問、セカンドオピニオン |
| `ask-antigravity-with-context` | テキスト、複数media、diff、履歴を添えたレビューや監査 |
| `antigravity-implement` | 複数mediaも参照できる、cleanなGitリポジトリでの実装委任と独立検収 |
| `list-antigravity-models` | モデル指定方法と現在のwrapper設定の確認 |
| `set-antigravity-model` | wrapperの既定モデルの保存、確認 |

`ask-*` は読み取り専用です。`antigravity-implement` だけが書き込みを伴い、ユーザーが明示的に実装委任した場合に限って起動します。

## 前提条件

- Antigravity CLI（`agy`）**1.5.8 以降**がインストール・認証済みであること。動作確認は 1.5.21 / 1.5.22(範囲は下記)。
  - wrapper は `--disable-slash-commands`(1.1.9 で追加)を常に付け、Agent Mode と `permissions.allow` の固定に `--settings` / `--mode` を使う。`--settings` の導入版は changelog に明記がなく、存在を確認できる最古の版が 1.5.8。それ未満では未知のフラグとして起動時エラーになり得る
  - `permissions.allow` を空に固定する挙動(accept-edits での `--mode` との併用を含む)は 1.5.22 で実測した。それ未満の版では未検証。固定が効かない版では、ユーザー設定の `allow` が非対話実行にも効く可能性がある
  - 1.5.21 で再実測したのは Agent Mode の固定、タイムアウト、画像生成、運用上の注意(下記)。それ以外の記述は、特記がない限り 1.2.7 時点の実測
- Windows PowerShell 5.1+、またはbash
- 実装委任では対象が現在の作業ディレクトリのGitリポジトリ（ユーザーが作業中のプロジェクト）で、開始時点のworktreeがcleanであること。委任のためにリポジトリを新規作成しない（同一セッションの再委任は helper の `-Session` / `--session` で継続可能）

## 構成と互換性

- `.agents/skills/`: Codex CLI と Antigravity CLI(`agy`) が読む正本。Agent Skills標準に合わせ、frontmatterは `name` と `description` のみ。
- `.claude/skills/`: Claude Code向け配布コピー。手動起動を保証するため `disable-model-invocation: true` と最小限の `allowed-tools` を追加。
- `scripts/`: 開発用正本。CLI呼び出し、実装、検収、画像生成物の取り込み(`antigravity-artifact`)を担うクロスプラットフォームhelper。
- `*/skills/<skill>/scripts/`: 配布用コピー。各Skillは必要なhelperを同梱し、共通 `$HOME/scripts` を前提にしません。

両ディレクトリの手順は同じ動作を意図しますが、frontmatterは機械的に同一化しません。機能変更時は `.agents` を先に更新し、Claude Code固有メタデータを保ったまま `.claude` へ同期してください。

## インストール

### Codex

プロジェクト内で使う場合は、このリポジトリの `.agents/skills/` をそのまま利用します。ユーザー全体へ導入する場合:

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-codex.ps1
```
```bash
bash scripts/install-for-codex.sh
```

### Claude Code

プロジェクト内で使う場合は `.claude/skills/` を利用します。ユーザー全体へ導入する場合:

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-claude-code.ps1
```
```bash
bash scripts/install-for-claude-code.sh
```

### Antigravity CLI (`agy`)

Antigravity CLI 自身のグローバルスキルとして導入します。CLI 版もフォルダ + `SKILL.md` 方式(`.agents` と同じ構造)を受け付けます。ソースは `.agents/skills/` を流用します。

このスキル群の主な想定ホストは Claude Code / Codex です。Antigravity CLI 自身への導入は自己呼び出しになるため用途は限定的ですが、会話履歴を持たない新規インスタンスへの同一モデル並列レビュー(fresh-context セカンドオピニオン)や、`antigravity-implement` の独立検収ハーネスとして使えます。不要であれば導入しなくて構いません。agy の中から wrapper を呼ぶと agy が入れ子で起動するので、後述の「呼び出し元のサンドボックス」の注意が当てはまります。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-antigravity.ps1
```
```bash
bash scripts/install-for-antigravity.sh
```

各 installer は配置ルートを bash の第1引数、PowerShell の `-DestinationRoot` で上書きできます。管理対象の5 skillだけを retire-then-promote 方式で更新し、他の skill は削除しません。更新に失敗した場合は skill 単位で旧版への復元を試みます。アンインストールするには、配置先の `skills/` から管理対象5ディレクトリを手動で削除してください。`$USERPROFILE\.agents\add_antigravitycli\` の bundle 共有設定は残して構いません。

Antigravity CLI 側では `SKILL.md` の frontmatter のうち `disable-model-invocation` や `allowed-tools` の解釈が公式ドキュメントに明記されていません(参考: [Antigravity CLI Skills](https://antigravity.google/docs/cli/plugins))。動作は代表 1 ケースで確認してから運用してください。

Antigravity CLI が公式にサポートする Plugin 形式(`plugin.json` + `plugins/<name>/skills/`)でラップして `agy plugin install <path>` する経路もあります。単独スキル配布で足りない場合はこちらを検討してください。

### helperと設定ファイルの配置

各Skillは自身のディレクトリ直下の `scripts/` に必要helperを同梱しています。プロジェクト配置でもユーザー全体への導入でも、別途 `$USERPROFILE\scripts`、`$USERPROFILE\.agents\scripts`、`$USERPROFILE\.gemini\scripts` へコピーする必要はありません。

一方で、モデル既定値などのruntime/user configはSkillごとに分けません。`set-antigravity-model` で保存した値を他Skillからも読むため、既定では次のbundle共有ファイルを使います。

```text
$USERPROFILE\.agents\add_antigravitycli\antigravity-wrapper.conf
```

優先順位は `-Model` / `--model`、`ANTIGRAVITY_WRAPPER_MODEL`、`ANTIGRAVITY_WRAPPER_CONFIG` または上記config、Antigravity CLI既定の順です。

開発時はrepo直下 `scripts/` を正本として編集し、配布コピーは同期toolで更新します。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1 -Check
```

## 使用例

```text
$ask-antigravity この設計のtrade-offを評価して
$ask-antigravity-with-context 現在のgit diffをセキュリティレビューして
$antigravity-implement issue #12を実装して。依存追加は禁止
$list-antigravity-models
$set-antigravity-model model-name
```

Claude Codeでは `/ask-antigravity ...` のように呼び出します。

### リポジトリを直接読ませる(ask-antigravity-with-context、既定では使わない)

既定では、`ask-antigravity-with-context` は `git diff` などをテキストで渡します。信頼できるリポジトリのコードレビューで、差分の周辺コードを agy に読ませたいときは、依頼の中で「リポジトリを直接読ませて」と明示すると、wrapper の `-WorkDir <リポジトリ>`(bash は `--workdir`)を使います。明示は依頼ごとに必要です。

```text
$ask-antigravity-with-context リポジトリを直接読ませて、現在のgit diffをレビューして
```

agy 1.5.22 で実測した挙動(Default モード。使い捨てのリポジトリで試した範囲):

| 操作 | 結果 |
|---|---|
| ワークスペース内のファイルの読み取り(パス指定) | できる。`.gitignore` の対象も読める |
| `.git/config`、ワークスペースの外(試した場所)の読み取り | 拒否 |
| 新規ファイルの作成(サブエージェント経由を含む)、シェルコマンド | 拒否(既存ファイルの編集は未測定) |
| ディレクトリ一覧・検索 | 確認した範囲では該当する tool が無い。読ませるファイルはパスで渡す |
| `search_web` | 承認なしで使える |
| リポジトリの `.agents/hooks.json`、`AGENTS.md` | 読み込まれ、hooks のコマンドは実行される |

- 承認の要る tool が一度でも拒否されると、回答全体が失われることがあります。スキルは、読ませるファイルを列挙し、`read_file` 以外の tool(`search_web` を含む)を使わないよう指示します。プロンプトでの指示に強制力はありません。
- 秘密情報を含むリポジトリでは使わないでください。agy は列挙していないファイルも読めます。スキルは事前に `.env` や鍵らしいファイルを確かめ、見つかればテキストで渡す方式を提案します。
- hooks・plugins・MCP の設定があるリポジトリでは、スキルは誰のリポジトリかに関わらず実行の前に止まり、内容を示して許可を求めます。
- スキルは実行の前後で `HEAD`、`git status --short --ignored`、差分のハッシュを比べます。実行前からある未追跡のファイルや `.gitignore` の対象のファイルの中身の変更などは検出できません。

## 安全設計

- プロンプトはコマンドラインへ直接展開せず、wrapperが安全な入力経路でCLIへ渡します。
- wrapperは値を取らないboolean `agy --sandbox` を常に有効化します。`read-only` や `workspace-write` のようなmode値は渡しません。
- wrapperは常に、wrapper所有の一時settingsファイル(作業ディレクトリの外、実行後に削除)を `agy --settings` に渡し、既定では `permissions.allow` を空に固定します。ユーザーの agy 設定の allow リストは headless 実行に持ち込まれず、既定では、承認の仕組みを通るシェルコマンドはどのモードでも拒否されます(例外は下の「コマンド実行のopt-in」。承認の仕組みを通らない経路は次項)。ユーザー設定の `permissions.deny` は引き続き有効です(既定の場合。opt-in との組み合わせは未測定)。実測したのはユーザー設定ファイル `~/.gemini/antigravity-cli/settings.json` で(1.5.22)、`~/.gemini/config/` 配下など、ほかの設定経路は未検証です。また、上書きするのは `permissions.allow` だけです。ユーザーが `/config` で Tool Permission(`proceed-in-sandbox` / `always-proceed`)や Non-Workspace Access を緩めている場合の挙動は未検証です。
- `permissions.allow` の固定で止まるのは、agy の承認の仕組みを通るツールの実行(シェルコマンドなど)だけです。agy のカスタマイズ機能で設定したコマンドは、承認の仕組みとは別に、agy 本体の動作として実行されます(意図された仕様かどうかは未確認)。
  - ワークスペースの `.agents/hooks.json` に書いたコマンドは、非対話実行でも、Default モードでも、`trustedWorkspaces` に無い場所でも実行されました(1.5.22、`--sandbox` あり、一時settingsの `permissions.allow` は空で実測)。ワークスペースの `AGENTS.md` も読み込まれます。
  - agy のドキュメントによると、`.agents/plugins/` の hooks や MCP サーバーの設定、`~/.gemini/config/` の設定も、同じようにコマンドを起動し得ます(未測定)。
  - ask 系のスキルは既定では wrapper 所有の空の一時ディレクトリで動くので(上の「リポジトリを直接読ませる」で `-WorkDir` を渡したときを除く)、リポジトリのカスタマイズは対象外になる想定です(リポジトリの外では、親のディレクトリの `AGENTS.md` を読まないことを 1.5.22 で確認。hooks の探索は未測定)。ユーザーのグローバル設定(`~/.gemini/config/` など)は読み込まれ得ます(実測したのは `~/.gemini/antigravity-cli/settings.json` だけ)。
  - `antigravity-implement` は対象リポジトリで動くので、そのリポジトリの hooks などが動きます。出どころの分からないリポジトリ(他人の PR のブランチなど)を渡す前に、`.agents/` 配下などの設定を確かめてください。
  - 自分のリポジトリでも、対話用に書いた hooks(通知、時間のかかる処理、自動コミットなど)が、委任の非対話実行でも動きます。
  - implement で agent が hooks などの設定や、それらが呼ぶスクリプトを書き換えると、次に agy を起動したとき(継続委任の次のラウンドなど)に、そのコマンドが動き得ます。もともとある hooks が呼ぶスクリプトを書き換えた場合は、同じ実行の中でも動き得ます。新しく書いた hooks の設定が同じ実行の中で効くかは未測定です。wrapper も helper もこれらを検出しません(出どころの確認や、agent による書き換えからの保護は、agy 本体の責任と考えています)。検収では、これらの変更がないかも確かめてください。
- wrapperはAgent Modeを固定します。既定は Default で、同じ一時settingsファイルの `agentMode` で指定します(`accept-edits` は `--mode` とsettingsを併用。settingsの `permissions.allow` は既定では空)。Default ではファイルの編集とシェルコマンドに承認が必要で、非対話実行では承認できないため自動拒否されます。つまり既定では、agent のツール操作としては実質的に読み取り専用です(下記のコマンド実行の opt-in を使ったときと、上記のカスタマイズで動くコマンドは別です)(1.5.21 で実測したのは編集の拒否。シェルコマンドの拒否は、1.5.21 では accept-edits で、1.5.22 では両モードで実測)。`antigravity-implement` は `accept-edits`(`agy --mode accept-edits`)を使い、既定ではワークスペース内の編集だけが承認なしで通ります。切り替えは `-AgentMode` / `--agent-mode`(許可値は `default` と `accept-edits` のみ)。既定では、ワークスペース外のファイルアクセスはagyの権限判定で拒否されますが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外です。
- コンテキストは依頼に必要な範囲だけを外部サービスへ送信します。
- `-Timeout` / `--timeout` は agy に作業させる時間で、`agy --print-timeout` に渡します。wrapper は agy の終了処理(結果出力後に最大30秒)を待つため、親側の強制終了はその時間に35秒を足した時点で行います(bash版で `--print-timeout` を別指定した場合は、その値に35秒を足します)。タイムアウトは終了コード2と `[ANTIGRAVITY_WRAPPER_ERROR] agy ... timed out after ...` で報告します。agy 側の打ち切り(終了コード3、`finished_reason` が `print_timeout`)も同じ扱いで、部分応答があれば先に出力します。タイムアウト以外の agy の終了コード3(API・agent エラー)は終了コード3のまま、`AGY_ERROR` の内容をエラー行に含めます。
- agy の子孫プロセス(コマンド・MCP・サブエージェントなど)が stdout / stderr を握ったまま残っても、wrapper は出力の読み取りを待ち続けません(issue #31)。残った子孫プロセス自体は、意図して止めていません(経緯は `docs/work-log/2026-12-05-issue-31-process-tree.md`)。
  - 止めない理由:
    - ワークスペースの hooks がバックグラウンドで、または切り離して起動したプロセスは、agy の終了後も残ります(Windows の agy 1.5.22 と、WSL の agy 1.5.25 で確認)。hooks はユーザーの設定で、動かし続けたくてそうしている場合があります。
    - agy は自分でも裏でプロセスを起動します(ログで確認できたのは、更新の確認用のプロセスの起動。agy の終了後まで残るかは確かめていません)。wrapper からは、agy が起動したものが必要なものか不要なものかを、安全に見分けられません。
    - 子孫だけを、ほかに影響を出さずに止める仕組みは OS ごとに別で、Windows 用の試作でも、無関係なプロセスを巻き込み得る点がレビューで見つかりました。
  - 実測の範囲: Windows の agy 1.5.22 で、opt-in で許可した `ping` を agy に裏で実行させた場合は、agy がその終わりを待ち、残りませんでした。許可したコマンドに自分で切り離して起動させる試験では、プロセスが起動したこと自体を確かめられていません。Linux での opt-in のコマンド、MCP、サブエージェントも確かめていません。つまり、これらが残らないとは言えません。
  - hooks が起動したプロセスを残したくない場合は、hooks の側で終わらせるか、バックグラウンドや切り離しを使わずに実行してください。
  - bash版: ストリームパーサは、result を受け取る前は親側の期限+5秒で打ち切ります(終了コード2、タイムアウトと同じ扱い)。result を受け取った後は、`min(親側の期限+5秒, result 受信+終了猶予)` まで EOF を待って読むのをやめます(終了猶予は上記の35秒)。この場合 result の内容だけで成否を判定し、agy の終了コードが 0 以外でも(パイプ切断や親の timeout による停止)失敗扱いにせず、stderr に `ANTIGRAVITY: stream drain cut after result (agy exit N)` を出します。ただし stderr に `AGY_ERROR:` 行がある場合は本物の agy エラーとして、agy の終了コードが 0 を含めて何であっても 3 とみなして `reason` で分類します(`print_timeout` は終了コード2、それ以外は終了コード3と `AGY_ERROR` の詳細)。result を受け取る前に fatal の `error` イベントがあった場合は、打ち切りでもタイムアウト(終了コード2)ではなく、従来どおり fatal error(終了コード1)として報告します。
  - bash版の注意: パーサの待ちの上限が効くのはパイプの右側だけです。`timeout` / `gtimeout` が無い環境(macOS の標準環境など)では、パーサは期限で抜けても、パイプ左側の agy が終わるまで wrapper は待ちます。つまりこの環境では、wrapper の終了を agy 自身の `--print-timeout` に頼ります(起動時に警告を出します)。
  - PowerShell版: agy の終了後、stdout と stderr は合わせて最大5秒(`ANTIGRAVITY_WRAPPER_EXIT_DRAIN_GRACE` で変更可。猶予0なら終了検知の直後に打ち切り)だけ読み、残りは破棄して診断行を出します。猶予が尽きた後は、stdout も stderr も新しい読み取りを始めません(既に完了していた読み取りだけを処理します)。そのため、子孫が書き続けても(改行なしの大量出力でも)終わります。stderr は読めた分を残し(保持は最後の約1MBまで。超えた古い部分は捨てて診断行で知らせます)、`AGY_ERROR:` 行などは分類と表示にそのまま使います。result を出した後も agy 本体が終わらず親側の期限で止めた場合は、bash版と同様に result の内容で判定し、`AGY_ERROR:` 行がある場合は 3 とみなして `reason` で分類します。stdout / stderr のどちらかを猶予で打ち切った場合も同じ規則で、`AGY_ERROR:` 行があれば agy の終了コード(0 を含む)に関わらず 3 とみなして分類します(bash版と同じ規則)。
  - PowerShell版の既存の制約: agy(とその子孫)が wrapper 自身の stdout / stderr のハンドルも引き継ぐため、wrapper の出力を pipe で受ける呼び出し側は、wrapper が終わった後も残った子孫が終わるまで EOF を待たされ得ます(上記のとおり、wrapper は子孫を止めません)。bash版は、POSIX 環境では agy の stdout がパーサへのパイプ、stderr がファイルで、wrapper 自身の stdout / stderr は agy に渡らないため、この影響を受けません。Windows の Git Bash 上でネイティブの子孫プロセスが標準以外のハンドルまで引き継ぐかどうかは未検証です。
- mediaは元ファイルを直接workspaceへ公開せず、wrapper所有の一時workspaceへcopyします。順序、元ファイル名、MIME、byte数をmanifest化します。
- ディレクトリ、symlink / reparse point、認識できない形式を拒否します。未検証形式を暗黙変換しません。
- helperの失敗sentinelとLLM回答を区別します。wrapper は `agy --output-format stream-json` を逐次解析して本文を到着順に出力し(tool の開始・完了は stderr の `ANTIGRAVITY: tool=...` 行)、headless で自動拒否された tool 権限(`denied_actions`)を `[ANTIGRAVITY_DENIED_ACTIONS]` 行で常に可視化します。応答が空で拒否がある場合は `[ANTIGRAVITY_WRAPPER_ERROR]` で失敗します。
- 実装委任前にclean treeとsnapshotを確認し、実行後はGit diffとテストを呼び出し元が独立検収します。wrapper が Agent Mode を Default / accept-edits に固定するため、既定では非対話実行で agent のシェルコマンドは自動拒否されます(1.5.21 で実測)。既定では wrapper が `permissions.allow` を空に固定するため、ユーザーの agy 設定(`~/.gemini/antigravity-cli/settings.json`)の `allow` に関係なく拒否されます(1.5.22 で実測)。既定では agent はテストを実行できないため、テストは呼び出し元が実行し、失敗ログを添えて同じセッションで再委任します（helper はセッションが記録した差分以外の変更があれば停止します）。
- implement helper は、agy を起動する前に `.git/config`、`.git/config.worktree`、hooks のディレクトリ(`.git/hooks/` と `core.hooksPath` の指定先)配下のファイルのハッシュを記録し、agy の終了後に git を一度も呼ばずにファイルを直接読んで比べます。ファイルの追加・削除・変更があれば、変わったファイルを示して `[ANTIGRAVITY_GIT_CONFIG_CHANGED]` と終了コード6で止まり、helper 側の検証(verify)もセッションの更新もしません(作業ツリーはそのまま残します)。書き換えられた設定(`core.fsmonitor` など)や hook は、誰かが次に git を実行した時点でコードを実行し得るためです。opt-in の有無に関係なく、毎回(継続委任の各ラウンドも)行います。hooks のディレクトリの中にあるシンボリックリンクやジャンクションは、リンク先の文字列を比べます。リンク先がファイルなら、その内容も比べます(リンク先がディレクトリのときは、中へは入りません)。`.git` がファイルの worktree では、その指す先を辿り、`.git` ファイルと `commondir` も比べます。記録や比較に失敗したときも止まります(agy の起動前なら `[ANTIGRAVITY_GIT_GUARD_FAILED]` と終了コード7で agy を起動しない。起動後なら変化ありと同じく終了コード6)。`.git/config` などが `include.path` / `includeIf.<条件>.path` で読み込むファイルも、条件を評価せずに辿って比べます(入れ子は深さ10まで。存在しない読み込み先は、後から作られたら検出します)。この解析は git を使わず独自に行うため、git が受け付ける書式でも読めなければ止まります(`%(prefix)/` や `~user/` で始まるパスも止まります)。`.git/info/` 配下、`~/.gitconfig`、環境変数による git の設定は対象外です。`core.hooksPath` で `.git/hooks` 以外のディレクトリを hook に指定している場合、そのディレクトリの中身も同じように記録して比べます。対象は、上記の config ファイル(読み込み先を含む)に書かれたすべての `core.hooksPath` の値です(どの値が有効になるかは評価しません。相対パスは作業ツリーの直下から、`~/` はホームディレクトリから解決します。`%(prefix)/` で始まる値、`~/` 以外の `~` で始まる値(`~user/` など)、空の値は解決できないため、記録の失敗として止まります。実行前から書かれていれば、agy を起動せずに終了コード7です)。指定先のディレクトリがまだ無い場合は「無い」ことを記録し、後から作られたら検出します。`core.hooksPath` の指定先も比べる対象なので、`core.hooksPath` が作業ツリー内のディレクトリ(`.githooks/` など)を指しているリポジトリでは、そのディレクトリのファイルを追加・変更・削除する委任は、このガードで止まります(そのディレクトリの変更は、委任せずに行ってください)。hooks のディレクトリ自体(`.git/hooks` や `core.hooksPath` の指定先)がシンボリックリンクやジャンクションのときは、リンク先の文字列に加えて、リンク先の中身も比べます。bash 版は、記録する通常ファイル(hook に限らず、config ファイルも)の実行可否(`test -x` の結果)も記録します。Linux などでは、内容が同じでも、実行可能にするだけで hook が有効になるためです。PowerShell 版は記録しません(Windows には実行ビットがないためです)。Windows の Git Bash で bash 版を使う場合、`chmod` で `test -x` の結果が変わらない環境では、実行可否の変化は記録に表れません。`core.hooksPath` を新たに書き足す変更は、config の変化として検出します。`~/.gitconfig` などリポジトリの外の config にだけ書かれた `core.hooksPath` は対象外です。
- implement helper は、検収に使う snapshot と、継続委任のセッションファイルを、次のように確かめます。
  - **実行の前後**: agy を起動する直前に、snapshot(`-Session` なしの実行で作る一時 snapshot も含む)とセッションファイルの種別と sha256 をメモリに取り、agy の終了後、検収の前に取り直して比べます。snapshot が変わっていたら、検収を行わずに `[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed.` を出し(bash 版は stderr、PowerShell 版は stdout)、終了コード1で終わります(セッションありの場合は、セッションを更新せずに終了コード4)。セッションファイルが変わっていたら、検収は行い、セッションファイルは上書きせずに終了コード4で終わります。
  - **回と回の間**: 1 回目に snapshot の sha256 をセッションファイル(`snapshot_sha256`)へ記録します。継続のときは、セッションファイルと snapshot(`<session>.snapshot`)が通常ファイルであること(リンクは不可)と、snapshot の sha256 が記録と一致することを確かめ、違えば agy を起動せずに終了コード1で終わります。
  - **`-CloseSession` / `--close-session`**: 継続のときと同じ検証(形式、リポジトリの一致、snapshot のパス)を通ったセッションだけを消します。snapshot を先に、セッションファイルを最後に消します。snapshot が記録と一致しない、または通常ファイルでないときは、何も消さずに終了コード1で終わります(ファイルを確かめて手で消してください)。snapshot がすでに無いときは、その旨を stderr に出してセッションファイルを消します。
  - **セッションの更新の失敗(終了コード4)**: メッセージの末尾に理由が付きます(`the snapshot changed during the run` / `the session file changed during the run` / 実行後の `git status` の失敗 / 書き込みの失敗)。セッションファイルは、同じディレクトリの一時ファイルに書いてから置き換え、置き換えた後に読み戻して確かめます。失敗しても、それまでのセッションファイルは消しません。
  - **lock**: `<session>.lock` は、この実行が書いた内容のままのときだけ消します。内容が変わっていたら、消さずに stderr へ警告を出します。
  - **変更の一覧**: `git status` に `--ignore-submodules=none` を付けて読みます(設定で隠したサブモジュールの変更も、変更として扱います)。PowerShell 版も、セッションが記録したパスとの照合で大文字小文字を区別します。
  - **以前の版で作ったセッション**: `snapshot_sha256` の無いセッションファイルは、継続も `-CloseSession` もできません(終了コード1)。セッションファイルと `<session>.snapshot` を手で消して、セッションを作り直してください。
- 実装委任時の共通制約は `scripts/antigravity-implement-safety.txt` で管理します。
- Windows の `.cmd` / `.bat` dispatch では、`WorkDir` などの引数にcmd.exe特殊文字を含めないでください。該当する入力はfail-closedで拒否します。
- commit、push、PR作成、既存変更の破棄、権限拡大は自動実行しません(コマンド実行の opt-in は、ユーザーの指示と呼び出しごとの鍵が必要です)。

### コマンド実行のopt-in

既定(`permissions.allow` を空に固定し、コマンドを実行させない)は変わりません。そのうえで、自己責任の opt-in を2つ用意しています(issue #34)。wrapper と implement helper の ps1 版・sh 版に、同じ形で用意しています。

| 目的 | PowerShell | bash |
|---|---|---|
| 許可するコマンドを1件指定 | `-AllowCommand "<コマンド>"` | `--allow-command "<コマンド>"` |
| 複数指定(UTF-8、1行1コマンド、空行と ASCII のスペース・タブだけの行は無視、BOM・CRLF可) | `-AllowCommandFile <path>` | `--allow-command-file <path>` |
| 承認そのものを外す(agy の `--dangerously-skip-permissions` を渡す) | `-DangerouslySkipPermissions` | `--dangerously-skip-permissions` |

- 許可したコマンドは、一時settingsの `permissions.allow` に `command(<コマンド>)` として入ります。照合はコマンド全体の完全一致を想定しています。根拠は `docs/work-log/2026-12-03-pin-empty-allow.md` で試した範囲だけで、agy の仕様として保証されたものではありません。引数を足したものや、`;`・`&&` でつないだものが拒否されるかは未検証です。引用符とバックスラッシュは、JSONとして正しくエスケープします。
- wrapper では、opt-in を `-SetModel` / `-ShowModel`(`--set-model` / `--show-model`)と同時には使えません(終了コード1)。
- 各オプションは1回まで指定できます(ps1 版は同じパラメータを繰り返せないため、sh 版も揃えています)。`-AllowCommand` と `-AllowCommandFile` を併用すると合算されます。`-DangerouslySkipPermissions` との併用もでき、その場合は承認がすべて外れます。
- ps1 版に引用符を含むコマンドを渡すときは、`-AllowCommandFile` を使ってください。Windows PowerShell 5.1 では、呼び出し元から ps1 へ引数を渡す時点で引用符が崩れることがあります(helper から wrapper への受け渡しは helper が一時ファイルで吸収しますが、呼び出し元から helper への受け渡しは吸収できません)。
- 鍵が無い(または `1` 以外の)ときや、入力の検証に違反したときは、agy を起動せずに終了コード1で終わります。wrapper の一時settings、helper の snapshot・セッションの記録・lock は作りません(helper が許可リストをまとめる一時ファイルは作りますが、終了時に削除します)。拒否するのは次のとおりです。
  - 制御文字(改行・タブを含む)と、不可視の書式文字(ゼロ幅文字、双方向の制御文字など)
  - 空文字、前後の空白(全角空白などを含む)
  - `*` を含むもの(1 文字として照合されるのか、ワイルドカードとして扱われるのかを判別できなかったため)
  - `regex:` で始まるもの(大文字小文字を区別しない)
  - 1件が UTF-8 で 1000 バイトを超えるもの、合計 11 件以上
- 括弧と引用符は許可します。agy 1.5.22 で、`command(python -c "print(6*7)")` を一時設定で直接渡したとき、そのコマンドが実行されました。このコマンド自体は `*` を含むので、このツールでは拒否されます。
- **環境変数の鍵**: どちらの opt-in も、環境変数 `ANTIGRAVITY_ALLOW_DANGEROUS` が厳密に `1` のときだけ有効です。環境変数だけを設定しても、opt-in のオプションを指定しない限り何も変わりません(オプションを指定しないときは、この環境変数を見ません)。呼び出しのたびに、コマンドの前に付けてください。
  - bash から: `ANTIGRAVITY_ALLOW_DANGEROUS=1 bash .../antigravity-implement.sh ...`。ps1 版も `ANTIGRAVITY_ALLOW_DANGEROUS=1 powershell -ExecutionPolicy Bypass -NoProfile -File .../antigravity-implement.ps1 ...` と書けます。
  - PowerShell から: `try { $env:ANTIGRAVITY_ALLOW_DANGEROUS='1'; powershell -ExecutionPolicy Bypass -NoProfile -File ... } finally { Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }`。中断されても、環境変数をセッションに残さないためです。
- この鍵は、呼び出し側の承認の仕組みと組み合わせて初めて効くもので、閉じ込めではありません。
  - 前提は、呼び出し側が「許可済みのコマンドを前方一致で照合し、環境変数を前に付けたコマンドを自動では許可しない」ことです。Claude Code の許可設定がこれに当たります。このとき、使うたびに人の承認が要ります。
  - 承認の画面で「今後は常に許可」を選んだ場合や、環境変数を常に設定している場合、承認は省かれます。Claude Code の auto mode のように、許可の判断を自動で行う設定でも、確認なしで通ることがあります(この PR の動作確認では、auto mode で確認なしに実行されました)。これらは自己責任です。
  - 別のエージェントや端末から直接実行するときは、その環境の承認の仕組み次第です。
- 起動時の情報行(stderr の `ANTIGRAVITY: workdir=...`)に `allow_commands=<件数> dangerous=<0|1>` を表示します。
- `-AllowCommandFile` が空、または空白だけの行しかないときは、0 件の opt-in として扱います(`allow` は空のまま。鍵は必要)。同じコマンドを重ねて書いた場合も1件ずつ数え、そのまま `allow` に入ります。
- implement の継続委任(`-Session`)では、opt-in はセッションに保存されません。使うラウンドごとに、オプションと環境変数を指定してください。
- implement helper は、同じオプションを wrapper へ渡します。プロンプトには、許可したコマンドの一覧(dangerous なら「コマンドの実行が許可されている」)と、「commit・push・外部送信・依存追加・破壊的操作の禁止は変わらない」旨を追記します。併用したときは、許可したコマンドの一覧と、実行が承認なしで許可されていることの両方を書きます。ただし、これは agy への指示で、技術的な強制ではありません。許可したコマンドや dangerous モードを通じて、agy が指示に反する操作をすること(読み込んだ内容に仕込まれた指示に従う場合を含む)は止められません。オプションなしのプロンプトと settings は、従来と同一です。
- SKILL.md で案内するのは `antigravity-implement` だけで、ユーザーがその依頼で明示的に指示したときに限ります。wrapper 自体は、ほかの用途や呼び出し元からも指定できます。`-DangerouslySkipPermissions` は agy の承認をすべて外すため、Default モードでもファイルの編集やほかのツールが承認なしで通る可能性があります(未測定)。その場合、「Default は実質的に読み取り専用」という前提は成り立ちません。

**危険性**: `antigravity-implement` でコマンドを許可すると、agy が自分で書いたコードを、許可したコマンド(テストランナーなど)を通して実行し得ます。許可リストは閉じ込めにならず、実行されるコードの中身は制限できません。次の実測は、agy 1.5.22、Windows 11、`--sandbox` あり、dangerous モード、使い捨てのリポジトリ、一時設定のみの条件です(issue #34)。Linux / macOS、ほかの版は未測定です。

| 確かめたこと | 結果 |
|---|---|
| `allow: []` のままでコマンドが実行されるか | 実行される(dangerous モードは `allow` を問わない) |
| 一時設定の `deny` に書いたコマンド | 拒否される(dangerous モードでも `deny` が優先される) |
| ワークスペース内への書き込み | 通る |
| ワークスペース外(Desktop)への書き込み | 拒否される |
| ワークスペース外の読み取り(Documents、`~/.ssh`、`~/.gemini`) | 拒否される |
| ワークスペース外の読み取り(`~/.gitconfig`、Desktop の一覧) | 読める |
| ネットワーク(http) | 通る |
| ネットワーク(https) | 失敗する(証明書の検証エラー。意図した遮断かは不明) |

- この環境では、Desktop への書き込みは拒否されました。ただし、試した書き込み先はそこだけです。OS の一時ディレクトリ(`%TEMP%` 等)へのコマンドからの書き込みは未測定です。agy のファイル操作の権限判定でも対象外とされているので、書き込めると考えてください。読み取りは一部しか閉じ込められず、ネットワークは閉じ込められません。
- 組み合わせると、次のことが起こり得ます。
  - ワークスペース内のファイル(`.env` などを含む)や、読み取れる外部のファイルを、http で外部へ送る。
  - ワークスペース内の `.git/hooks` や `.git/config` を書き換える。これは `git diff` には出ず、呼び出し元が後で git を実行したときに、任意のコードが実行される原因になり得ます。implement helper は、これを検出して止まります(上記。対象外のファイルがある点に注意)。
  - agy に引き継がれた環境変数(API キーなど)を読み取る(未測定)。wrapper は `ANTIGRAVITY_ALLOW_DANGEROUS` だけは agy に引き継ぎません(agy 配下から鍵付きで wrapper を呼び直せないようにするため)。
- 未測定なのは、ps1 版が cmd.exe を経由して起動した場合と、ユーザー設定の `deny` との組み合わせです(試したのは一時設定の `deny` だけ)。

## 複数media

画像に限定せず、認識可能な画像・音声・動画・PDFを順序付きで渡せます。PNG、JPEG、WAV、MP3、MP4は実CLI probe済みです。それ以外はunit testでstagingを確認した段階では`experimental`と表示し、形式別E2Eが完了するまで対応保証済みとは扱いません。

| 状態 | MIME |
|---|---|
| `probe-verified` | `image/png`, `image/jpeg`, `audio/wav`, `audio/mpeg`, `video/mp4` |
| `experimental` | GIF, WebP, BMP, TIFF, SVG, PDF, FLAC, OGG, MOV, WebM, AVI |

これは「任意バイナリ対応」ではありません。magic bytesまたはOSのmedia判定で認識でき、allowlistに含まれる通常ファイルだけを受け付けます。

Windowsでは絶対pathを1行1件で記載したUTF-8リストを使います。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\antigravity-wrapper.ps1 `
    -Prompt "順番に比較して" -AttachmentList "C:\path\attachments.txt"
```

bashでは同じ`--attachment`を反復します。

```bash
bash scripts/antigravity-wrapper.sh --prompt "順番に比較して" \
  --attachment "/path/first.png" \
  --attachment "/path/second.wav" \
  --attachment "/path/third.mp4"
```

正常ワークロードの実測前に一律size capを設けていません。総byte数を実行前に表示し、利用者が送信量を判断できるようにします。

## 運用上の注意(agy 1.5.x)

- **会話データの蓄積**: agy 1.5.15 以降は保存済みの会話を自動で削除しません(それ以前は直近500件を超えた分を起動時に削除していた)。wrapper は毎回 `--new-project` で新しい会話を作るので、使い続けると `~/.gemini/antigravity-cli/conversations` と `brain/` が増え続けます(本リポジトリの開発端末では 122 件で約 51MB と約 34MB)。定期的に整理してください。
  ```text
  agy conversations list                          # 一覧と使用量
  agy conversations clean --older-than 30d --dry-run   # 削除対象の確認
  agy conversations clean --older-than 30d        # 削除(確認あり。-y で省略)
  agy conversations compact                       # 重複メタデータの圧縮(元ファイルはバックアップとして残る)
  ```
  `clean` は会話をサブエージェントごと削除します。画像生成物(`brain/` 配下)も消えるかは未検証なので、必要な画像は先に `antigravity-artifact import` で取り込んでください。
- **呼び出し元のサンドボックス**: wrapper は agy を子プロセスとして起動します。agy はネットワークと `~/.gemini/antigravity-cli/` への読み書きを必要とし、wrapper 自身も OS の一時ディレクトリ(`%TEMP%` / `$TMPDIR`)に作業ディレクトリ・media のコピー・一時 settings ファイルを書きます。呼び出し元(Codex や Claude Code、agy 自身)がコマンドを OS のサンドボックス内で実行していて、これらを許可していない場合、agy の起動や認証が失敗し得ます。その場合は呼び出し元のサンドボックスの外で wrapper を実行してください(サンドボックスごとの挙動は未実測)。
- **Windows の terminal sandbox**: agy の terminal sandbox は Windows 11 24H2 以降で使えます。Windows 10 と 24H2 未満の Windows 11 では無効になり、コマンドは承認を求める方式に戻ります(changelog 1.4.1)。wrapper が固定する Agent Mode ではシェルコマンドが承認の対象なので、headless では自動拒否されます。これを実測したのは Windows 11 24H2 以降の端末だけで、Windows 10、24H2 未満、macOS / Linux での挙動は未実測です。
- **PowerShell スクリプトの文字コード**: agy 1.5.3 以降、agy のファイルツールは非 ASCII を含む `.ps1` / `.psm1` / `.psd1` を UTF-8 BOM 付きで書きます(Windows PowerShell 5.1 互換のため)。実装委任の検収で、BOM の差分を想定外の変更と誤認しないでください。

## テスト

実通信を必要としないunit testを先に実行してください。

```powershell
Get-ChildItem scripts\tests\test-*.ps1 | ForEach-Object {
    powershell -ExecutionPolicy Bypass -NoProfile -File $_.FullName
}
```

実際のAntigravity CLIを使うE2Eは、認証、課金、レート制限を確認してから代表ケース1件で実行してください。

## トラブルシューティング

`Please sign in...` と表示される場合は、wrapperやスキルの問題ではなくAntigravity CLIが未認証です。Antigravity CLIでサインインを完了してから再実行してください。認証を伴うE2Eを自動で繰り返さないでください。

wrapper の応答が依頼と無関係に `--print-timeout` フラグの解説になる場合、bundle 内の wrapper が古い（`--print` を渡す旧版）状態です。installer を再実行して更新してください。

`[ANTIGRAVITY_WRAPPER_ERROR] agy produced no response because tool permissions were denied in headless mode.` と `[ANTIGRAVITY_DENIED_ACTIONS] ...` が出る場合、agent がシェルコマンド等の承認を要する tool を使おうとし、非対話実行のため自動拒否されています。wrapper が固定する Agent Mode(Default / accept-edits)では、シェルコマンドとワークスペース外のファイルアクセスが該当します(1.5.21 で実測)。レビュー・質問用途では「tool を使わずコンテキストだけで答える」旨を指示に含めてください。実装委任でテスト実行やファイル複製が必要な場合の扱いは issue #17 を参照してください。

Bash 版 wrapper は JSON 解析に `python3`、`python`、`node`(逐次出力)、または `jq`(完了後にまとめて出力)を使います。いずれも無い環境では従来の text 出力に戻り、拒否検知は無効になります(stderr に警告)。

## 運用方針

個人開発・個人管理のプロジェクトです。利用・forkは歓迎しますが、issueやPRへの応答・取り込みは保証しません。脆弱性の報告は issue ではなく [SECURITY.md](SECURITY.md) の手順(GitHub Private Vulnerability Reporting)でお願いします。

## ライセンス

[MIT License](LICENSE)
