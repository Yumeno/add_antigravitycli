# 作業記録 2026-12-09 — 継続委任(セッション)の検証と後始末を揃える (#46)

## 結論

implement helper(`antigravity-implement.sh` / `.ps1`)の継続委任(セッション)の検証と後始末を、add_codexcli 側(Yumeno/add_codexcli#57)に揃えた。終了コードの割り当てとセッションファイルの形式(sh は `key=value`、ps1 は JSON)は、こちらのものを変えていない。

## 変更

sh / ps1 共通:

- **実行の前後の照合**: agy を起動する直前(git 実行ガードの記録の直後)に、検収に使う snapshot とセッションファイルの指紋(種別と sha256)をメモリに取り、ガードの比較が通った後、検収の前に取り直して比べる。`-Session` なしの実行の一時 snapshot も対象。
  - snapshot が変わっていたら検収を行わず、`[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed.` を出す(出力先は、それぞれの既存の検収エラーと同じで、sh は stderr、ps1 は stdout)。セッションなしは終了コード 1、セッションありは更新せずに終了コード 4。
  - セッションファイルが変わっていたら、検収は行い、上書きせずに終了コード 4。
- **回と回の間の照合**: 1 回目に snapshot の sha256 をセッションファイルの `snapshot_sha256` に記録し、以後の回も同じ値を書く。継続の事前確認で、snapshot が通常ファイルであることと、sha256 が記録と一致することを確かめる。違えば agy を起動せずに終了コード 1。
- **`--close-session` / `-CloseSession`**: lock を取った後、継続と同じ検証(形式、未知のフィールド、version、リポジトリの一致、snapshot のパス。sh は重複したフィールドも拒否する。ps1 は JSON の重複したキーを検出できない)を行う。snapshot を先に、セッションファイルを最後に消す。snapshot が記録と一致しない、または通常ファイルでないときは、何も消さずに終了コード 1。snapshot が無いときは stderr に出して、セッションファイルを消す。
- **変更の一覧**: `git status` に `--ignore-submodules=none` を付けた(セッションの変更の一覧と、開始時の clean の確認の両方)。
- **lock**: 作成した時点で保持扱いにする。書いた内容(pid、時刻、乱数の token)をメモリに持ち、解放のときは内容が一致する場合だけ消す。一致しなければ残して stderr に警告を出す。
- **セッションファイルの書き込み**: 同じディレクトリの一時ファイルに書いてから置き換え、置き換えた後に読み戻して比べる。宛先がディレクトリやリンクなら置き換えない(ps1 の関数は、宛先が無い場合も拒否する。sh の関数は、無ければ作る。どちらも、呼び出す前にセッションファイルを排他で作っている)。失敗しても、それまでのセッションファイルは消さない。1 回目で、セッションファイルを排他で作った後に sha256 の取得か書き込みに失敗したときは、その実行が作ったセッションファイルと snapshot を消して終了コード 1(排他での作成そのものに失敗したときの snapshot の扱いは、変更前のまま)。
- **実行後の `git status` の失敗**: セッションの更新の失敗(終了コード 4)として扱う。実行前の失敗は従来どおり終了コード 1。issue では sh だけの項目だったが、ps1 も同じ経路(終了コード 1)だったので揃えた。
- 終了コード 4 のメッセージの末尾に理由を付けた(`... (wrapper_exit=N verify_exit=N): <理由>`)。

sh のみ:

- 空の `owned=` を読み飛ばさずに拒否する。

ps1 のみ:

- owned の照合と重複の除去を、大文字小文字を区別する比較(Ordinal)にした。

テスト用の偽 agy:

- sh に `FAKE_AGY_APPEND_FILE` / `FAKE_AGY_APPEND_TEXT`、`FAKE_AGY_CLOBBER_GLOB`、`FAKE_AGY_DIRREP`、ps1 に `FAKE_APPEND_FILE` / `FAKE_APPEND_TEXT`、`FAKE_CLOBBER_DIR` / `FAKE_CLOBBER_FILTER`、`FAKE_DIRREP` を足した。指定しなければ何もしない。

文書:

- README に snapshot とセッションの確認の説明を足し、implement スキルの SKILL.md(`.claude` / `.agents`)に、各エラーのときの呼び出し元の動きを足した。

## 持ち込まなかったもの

- add_codexcli 側の終了コード 5、終了コードの優先順位の変更、結果行(`[CODEX_IMPLEMENT_RESULT]`)。
- セッションファイルの形式の統一(add_codexcli 側は sh / ps1 とも `key=value`)。

## 利用者への影響

- `snapshot_sha256` の無いセッションファイル(以前の版で作ったもの)は、継続も `--close-session` もできない(終了コード 1)。エラーに、セッションファイルと `.snapshot` を手で消して作り直す旨を出す。読み込みの互換は入れていない。README に書いた。
- 設定(`diff.ignoreSubmodules` など)で隠していたサブモジュールの変更が、変更として扱われる。開始時の clean の確認で止まる場合がある。
- ps1 で、大文字小文字だけが違うパスは、セッションが記録したパスとは別のものとして扱われる。

## テスト

| スイート | 環境 | 結果 |
|---|---|---|
| test-implement.sh | Git Bash(Windows 11) | 127/127。うち 3 件は SKIP(`guard_hookspath_drive_form_is_relative`、`guard_hook_exec_bit`、`s46_write_readonly_dir`: 読み取り専用のディレクトリを作れない) |
| test-implement.sh | WSL(bash 5.2.21) | 127/127。SKIP なし |
| test-implement.ps1 | Windows PowerShell 5.1 | OK。#46 のケースは 41 件。SKIP は、管理者権限が要るリンクの作成 3 件(以前からあるもの) |
| test-skill-bundles.ps1 / sync-skill-scripts -Check | Windows PowerShell 5.1 | OK / 同期済み |

Git Bash での実行は、仕様レビューを受けてエラー文を 1 か所変える前のもの。WSL と ps1 は、変えた後に流し直した(Git Bash は、下の「PR を出した後の追加の確認」で流し直した)。

追加したテストは、sh が 46 件(`s46_*`)、ps1 が 41 件。

変更前のスクリプトで新しいテストを流した結果(実装を任せた Sonnet の報告。レビュー後に足したテストは含まない):

- sh: 44 件中 32 件が失敗。通った 12 件は、変更前でも成り立つ動作の確認(通常の close、lock の通常の削除、実行前の `git status` の失敗など)と、Git Bash での SKIP 1 件。
- ps1: 代表の 7 件を流し、7 件とも失敗。

## レビュー

- コード(Codex、gpt-6-sol): 2 巡で Critical / Major なし。
  - 1 巡目の Major「close がセッションファイルの位置のリンクを辿る」は、変更前からある検査(`Session file must not be a link.`。lock を取る前に、継続と close の両方で拒否する)を見落とした指摘だった。コードは変えず、継続と close の両方でリンク先と snapshot が残ることを確かめるテストを足した。
  - 1 巡目の Minor(ps1 の close のテストが agy の非起動を確かめていない)は直した。
  - 2 巡目の Minor のうち、ps1 が JSON の重複したキーを検出できない点は、今回の変更より前からの動作で、手を入れていない。

- 仕様(agy): 2 巡で Critical / Major なし。
  - 1 巡目の Major 4 件: 継続時の snapshot の不一致のエラー文が、同じ理由で拒否される `--close-session` を案内していた(手で消す案内に直した)。SKILL.md の lock の警告が、呼び出し元が自分で消すと読める書き方だった。snapshot の変更による停止が、SKILL.md の継続委任の手順にしか書かれていなかった。作業記録の重複フィールドの記述が ps1 の動作と合っていなかった。いずれも直した。
  - 2 巡目の Minor 2 件(終了コード 4 のときに `-CloseSession` も行わないこと、close が何も消さない条件の書き方)も SKILL.md に反映した。

## 確かめていないこと

- 宛先の確認と置き換えの間に宛先がすり替えられる場合の動作。置き換えた後の再確認で拾う実装だが、競合を起こしてのテストはしていない。
- lock の内容を書けなかったときの経路と、指紋を取れなかったときの経路。コードを読んだだけで、テストで再現していない。
- ps1 のセッションファイルの置き換え(`[IO.File]::Replace`)が失敗する場合と、読み取り専用のディレクトリの場合。
- macOS、PowerShell 7。
- 実物の agy が、実行中に snapshot やセッションファイルを書き換える場合。偽 agy のテストでは確かめた。

## PR を出した後の追加の確認(2026-12-09)

PR #47 のコード(7492a17)で流した。コードの変更は出なかった。

| スイート | 環境 | 結果 |
|---|---|---|
| test-implement.sh | Git Bash(Windows 11) | 127/127。SKIP は上と同じ 3 件 |
| test-wrapper.sh | Git Bash(Windows 11) | 84/84 |
| test-wrapper.ps1 | Windows PowerShell 5.1 | 85 件すべて通過 |

実物の agy(小さな試験用リポジトリ。`calc.py` に関数を 1 つずつ足す仕様)での通し。ps1 と sh(Git Bash)のそれぞれで行い、結果は同じだった。

| 手順 | 結果 |
|---|---|
| 1 回目(`-Session` 付き) | 終了コード 0、`[ANTIGRAVITY_SESSION] round=1 owned=1`。セッションファイルに `snapshot_sha256` が書かれている |
| 継続 | 終了コード 0、`round=2 owned=1` |
| snapshot に 1 文字足して継続 | 終了コード 1。agy は起動しない |
| snapshot に 1 文字足したまま close | 終了コード 1。セッションファイルも snapshot も残り、lock は残らない |
| snapshot を元に戻して close | 終了コード 0。セッションファイルと snapshot が消える |
