---
name: antigravity-implement
description: Antigravity CLIを実装担当として起動し、必要に応じて複数の画像・音声・動画・PDFを参照させ、cleanなGitリポジトリを最小権限で編集させて変更を独立検収する。ユーザーがこのスキルまたはAntigravityへの実装委任を明示した場合に限って使う。
disable-model-invocation: true
allowed-tools: Bash Read Grep Glob
---

# Antigravityへ実装を委任する

`$ARGUMENTS` を実装指示として使う。質問やレビューから自動起動しない。

1. 対象は現在の作業ディレクトリのリポジトリ（ユーザーが作業中のプロジェクト）とし、それがGitリポジトリか確認する。委任のためにリポジトリを新規作成しない。
2. `git status --short` がcleanでなければ停止する。stash、reset、checkoutを行わない（同一セッションの2回目以降は下記の継続委任を使う）。
3. `HEAD`、ブランチ、statusを記録する。「ワークスペースのカスタマイズ」節に従い、hooksなどの設定を確かめる。
4. 変更範囲、禁止範囲、受け入れ条件、テストをUTF-8の一時仕様ファイルへ明記する。既定ではagentはシェルコマンド（テスト・ビルド・git）を実行できない前提で書く（非対話実行では自動拒否される。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく拒否される。安全制約テキストで禁止済み）。ただし、拒否されるのは承認の仕組みを通るものだけで、対象リポジトリの `.agents/hooks.json` など、agyのカスタマイズで設定したコマンドは承認とは別に実行される(下記「ワークスペースのカスタマイズ」)。テストは自分が実行する。ユーザーがその依頼で明示的に指示したときだけ、下記の「コマンド実行のopt-in」でagentにコマンドを許可できる。
5. commit、push、PR、依存追加、破壊的操作を許可しない。承認回避フラグ（`-DangerouslySkipPermissions` / `--dangerously-skip-permissions`）は既定では使わない。ユーザーがその依頼で明示的に指示したときだけ、下記のopt-inとして使える。
6. この `SKILL.md` のディレクトリ（通常 `$CLAUDE_SKILL_DIR`）直下の `scripts/` を絶対パスへ解決し、同梱されたhelperを単独コマンドで呼ぶ。現在の作業ディレクトリや共通 `$HOME/scripts` を前提にしない。

```bash
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-implement.ps1" -SpecFile "C:/absolute/spec.txt" -Repo "C:/absolute/repo"
```

複数mediaは絶対pathを1行1件で並べたUTF-8ファイルを作り、`-AttachmentList`で渡す。

```bash
bash "<解決したscripts>/antigravity-implement.sh" --spec-file "/absolute/spec.txt" --repo "/absolute/repo"
```

bashでは`--attachment`を必要な数だけ順序どおり反復する。

7. helperがagentの実行後に `.git/config`・`.git/config.worktree`・hooks のディレクトリ(`.git/hooks` と `core.hooksPath` の指定先)などの変化を検出して止まったとき(`[ANTIGRAVITY_GIT_CONFIG_CHANGED]`、終了コード6。agentの実行後に記録や比較に失敗したときも同じ終了コード6)は、そこで止まる。gitコマンド、テスト、`-CloseSession` などのセッション操作へ進まず、表示されたファイル(あれば読むだけにする)や原因をユーザーへ報告する(gitを実行した時点で、書き換えられた設定やhookのコードが実行され得るため)。agentの実行前の記録の失敗(`[ANTIGRAVITY_GIT_GUARD_FAILED]`、終了コード7。agyは起動していない)のときも、そこで止まり、表示された原因をユーザーへ報告する。`[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed.` が出たとき(終了コード1、`-Session` ありなら4。`-Session` なしの実行でも起こる)は、helperの検収が行われていない。このときも、そこで止まり、ユーザーへ報告する。以下は、これらの停止が無かったときの手順。成功申告を信用せず、`git status --short`、`git diff --stat`、`git diff` と受け入れテストを自分で確認する。agentの `### Verification Plan` は提案にすぎない。差分を読んでから実行するテストを自分で選ぶ。
10. 継続委任(毎ラウンド、手順7と8の検査を通ってから次へ進む): 1回目は `-Session <リポジトリ外のパス>`（bashは `--session`）を付けて実行する。テストが失敗したら、失敗ログの要点（コマンドと終了コード、失敗テスト名、例外型・ファイル・行番号、期待値と実際値、呼び出し元が追加した受け入れテストならその抜粋、修正を許可するファイル。成功ログ・ライブラリ内部のトレース・ANSI 制御文字・新要件は含めない）と「この失敗だけを直す」旨の新しい仕様ファイルで同じ `-Session` を付けて再実行する。helperはworking treeの変更がセッション記録の範囲内かを確認し、範囲外なら一覧を出して停止する。自分のテスト実行の副産物（`__pycache__` 等）が原因なら一覧を確認して `-AdoptChanges`（`--adopt-changes`）で取り込み、それ以外は取り込まずstashやresetもせず報告する。反復は既定3回まで。終了時に `-Session <path> -CloseSession`（`--close-session`）で削除する。実行中は `<session>.lock` で並行実行を拒否し、異常終了で残ったlockはプロセス停止を確認して手動で削除する。セッションファイルは手で編集しない（改竄検査で拒否される）。`-Session` なしは従来どおりの単発実行。
    - helperは、agentの実行の前後で、検収に使うsnapshot(`-Session` なしの実行も含む)とセッションファイルが変わっていないかを確かめる。`[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed.` が出たとき(終了コード1、セッションありなら4)は、helperの検収は行われていない。そこで止まり、ユーザーへ報告する。
    - 終了コード4(`Could not update session file ... : <理由>`)のときは、セッションは更新されていない。同じ `-Session` で続けず、`-CloseSession` も行わず、表示された理由をユーザーへ報告する。
    - 継続のとき、helperはsnapshot(`<session>.snapshot`)が1回目に記録したsha256と一致するかを確かめ、違えばagyを起動せずに終了コード1で止まる。`-CloseSession` も同じ検証を行い、snapshotが一致しないとき(通常ファイルでないときも)は、何も消さずに終了コード1で止まる。どちらの場合も、ファイルを自分で消さず、ユーザーへ報告する。
    - `snapshot_sha256` の無いセッションファイル(以前の版で作ったもの)は、継続も `-CloseSession` もできない。エラーの案内どおり、ユーザーに確認してからセッションファイルと `<session>.snapshot` を手で消し、セッションを作り直す。
    - 終了時に `<session>.lock` の内容が変わっていた場合、helperはlockを消さずに警告を出す。このlockは自分で消さず、警告と残ったlockのパスをユーザーへ報告する。
8. 依頼外変更、秘密情報、生成物、依存追加、危険なコマンド、テスト弱体化、hooksなどの設定の変更(「ワークスペースのカスタマイズ」節)を検査し、変更ファイル、テスト結果、残課題(opt-inを使ったときは、使ったオプションと許可したコマンドも)を報告する。問題があっても無断で変更を破棄しない。
9. 自分が作成した一時仕様ファイルと許可リストのファイル(`-AllowCommandFile` / `--allow-command-file`)だけを削除する。

wrapperはAntigravity CLIのboolean `--sandbox` を常に有効化する。sandboxへmode値を渡そうとしない。wrapperはAgent Modeを固定する。このスキルは helper 経由で `accept-edits`(既定ではagentのツール操作としてはワークスペース内の読み書きのみ。下記のopt-inを使ったときはコマンドの実行も加わり、`-DangerouslySkipPermissions` ではほかの承認も外れ得る)を指定する。`-AgentMode` / `--agent-mode` は `default` と `accept-edits` のみ許可。既定では、ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。

## ワークスペースのカスタマイズ(hooks など)

- agyは対象リポジトリの `.agents/hooks.json` に書かれたコマンドを、非対話実行でも、`permissions.allow` が空でも実行する(1.5.22で実測)。`AGENTS.md` も読み込む。`.agents/plugins/` の hooks や MCP の設定も、agyのドキュメントによるとコマンドを起動し得る(未測定)。wrapperとhelperはこれらを止めない、検出もしない。
- 委任の前(実行前チェックの手順3)に、対象リポジトリに `.agents/`(agyのドキュメントによると `.agent/`・`_agents/`・`_agent/` も同じ扱い)や `AGENTS.md`・`GEMINI.md` があるかを確かめる。
  - hooks、plugins、MCPの設定があれば、何を実行するか(呼ばれるスクリプトを含む)を読み、ユーザーへ伝える。
  - それらがあり、かつユーザー自身が管理するリポジトリと確認できない場合(他人のPRのブランチ、外部リポジトリのクローンなど)は、委任してよいかをユーザーに確かめてから進める。ユーザー自身が管理するリポジトリなら、hooks などがあっても内容を伝えたうえで進める(確認で止めない)。hooks などが無ければ何も伝えずに進める。
  - `AGENTS.md`・`GEMINI.md` はコマンドを起動しないが、agentへの指示として読み込まれる。あれば内容を把握し、仕様ファイルや安全制約と食い違う指示があればユーザーへ伝える。
- 検収で、agentが次を変更・追加していないかを確かめる: `.agents/` などの配下のファイル、`AGENTS.md`・`GEMINI.md`、事前に確かめたhooks・plugins・MCPの設定が呼ぶスクリプト。変更があれば、継続委任をするかどうかに関わらずユーザーへ報告し、ユーザーの承認なしに次の委任(継続委任の次のラウンドを含む)へ進まない(次の起動でそのコマンドが動くため。もともとあるhooksが呼ぶスクリプトの変更は、同じ実行の中でも動き得る。新しく書いた設定が同じ実行の中で効くかは未測定なので、「まだ実行されていない」とは断定しない)。

## コマンド実行のopt-in(既定では使わない)

- 使う条件: ユーザーがその依頼で、agentにコマンドを実行させることを明示的に指示したときだけ使う。「テストが通るまで直させて」のような依頼だけでは使わない(既定どおり、自分がテストを回して継続委任する)。自分の判断で足さない。許可すべきコマンドが分からないときは、`-DangerouslySkipPermissions` に切り替えず、ユーザーに確認する。
- オプション(各1回まで。`--attachment` と違い反復しない。併用は可):
  - `-AllowCommand "<1件>"`(bashは `--allow-command`): そのコマンドを許可する。照合はコマンド全体の完全一致を想定している。ただし、引数を足したものや `;`・`&&` でつないだものが拒否されるかは、未検証。
  - `-AllowCommandFile <path>`(bashは `--allow-command-file`): 複数のとき。UTF-8で1行1コマンド。リポジトリの外に作り、実行後に削除する。ps1版では、引用符を含むコマンドもこちらで渡す。
  - `-DangerouslySkipPermissions`(bashは `--dangerously-skip-permissions`): agyの承認をすべて外す。コマンド以外(ファイル操作やほかのツール)の承認も外れ得る。ユーザーがこれを明示したときだけ使う。
  - 拒否される入力: 空文字、制御文字・不可視の書式文字、前後の空白、`*`、`regex:` で始まるもの(大文字小文字を区別しない)。1件はUTF-8で1000バイトまで。件数は `-AllowCommand` と `-AllowCommandFile` を合わせて10件まで。
- 環境変数の鍵: 呼び出しのたびに、コマンドの前に `ANTIGRAVITY_ALLOW_DANGEROUS=1` を付ける。常時設定しない。
  - bashから(優先。単独コマンドのまま渡せる): `ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "<解決したscripts>/antigravity-implement.sh" ...` / `ANTIGRAVITY_ALLOW_DANGEROUS=1 powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-implement.ps1" ...`
  - PowerShellから: `try { $env:ANTIGRAVITY_ALLOW_DANGEROUS='1'; powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-implement.ps1" ... } finally { Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }`
- 仕様ファイルには、許可したコマンドを何のために実行させるかを書く。「コマンドを実行しない」とは書かない。
- helperは、許可したコマンドの一覧(dangerousなら、実行が許可されていること。併用ならその両方)と、ほかの禁止事項(commit・push・外部送信・依存追加・破壊的操作)が変わらないことを、agentへの指示に追記する。ただし、これは指示であって技術的な強制ではない。許可したコマンドはagentが書いたコードを実行し得るので、許可リストは閉じ込めにならない。
- 継続委任(`-Session` / `--session`)では、opt-inを毎回指定する(セッションには保存されない)。同じ依頼の継続なら、ユーザーの指示は2回目以降にも及ぶ。agentがコマンドで作ったファイル(ビルド成果物など)はagentの変更として扱い、検収で不要な生成物がないかを確かめる。
- opt-inを使っても、独立検収(差分を読み、自分でテストを実行する)は省略しない。agentがテストを実行したという報告は根拠にしない。
- 検収報告に、使ったオプションと許可したコマンドを書く。

## 画像アセットの生成・編集

Antigravity CLIは画像生成を内包しており、このスキルのフロー(仕様書 → wrapper → 検収)のまま画像アセットの生成・編集を委任できる。画像タスクの仕様書を書く前に、このスキル同梱の `references/image-generation.md`(この `SKILL.md` と同じディレクトリの `references/` 配下)を読むこと。要点: headless では agent のシェルコマンドが権限拒否され(1.2.7 は sandbox 下、1.5.21 は Agent Mode accept-edits で実測)、生成物を指定パスへ複製・変換させると拒否で失敗する(1.2.7 で実測。1.5.21 ではコマンドの拒否を確認済みで、複製・変換そのものは再試行していない)。仕様書では「複製・変換・コマンド実行をしない」「`ARTIFACT_PATH:` に生成物の絶対パスを報告する」と指示する(1.2.7 と 1.5.21 で各 1 件確認)。1.2.16 以降、画像生成は組み込みの `image-generator` サブエージェントに委譲されるが、保存先は親会話の `brain/<conversation-id>/` 直下のままで、次の取り込み手順はそのまま使える(1.5.21 で生成・編集を各 1 件確認)。helper の自動検収は生成物を見ないので、helper 終了後に host が同梱の `<解決したscripts>/antigravity-artifact.ps1 import -Repo <repo> -ConversationId <wrapper が stderr に出す conversation_id> -Source <ARTIFACT_PATH> -Destination <repo 内パス>`(bash は `--repo/--conversation-id/--source/--destination`)で取り込む。helper が実体パス(`brain/<conversation-id>/` 直下、別会話・link 拒否)・magic bytes・寸法・拡張子一致・保護対象・上書き(`-Overwrite` 必須)を検査し SHA-256 付きで `[ANTIGRAVITY_ARTIFACT_OK]` を出す。destination の拡張子は `ARTIFACT_PATH` の実体(通常 `.jpg`)に合わせ、親ディレクトリは事前に作る。PNG が必要なら取り込み後に host が変換し、目視は省かない。仕様書にはアスペクト比(`1:1` 既定、`16:9`/`9:16`/`4:3`/`3:4`/`3:2`/`2:3`)を書き、UI アセットは「デバイスフレームを含めず UI 画面のみ」を明記する。編集はリファレンス画像の絶対パス(最大 3 枚は 1.2.7 のツール定義で、サブエージェント経由で同じかは未検証。パス直書きは 1.1.1 と 1.5.21 で実測。リファレンス画像は対象リポジトリの中に置く。accept-edits ではワークスペース外の読み取りが拒否されるため、外にある画像は先にリポジトリへ取り込む)を書き、変更点の限定列挙 + 維持項目の明示列挙で指示する。生成モデル名は応答に出ないため報告させない・推測で書かない。検収ではmagic bytes・バイト数・目視を省かない。
