# 作業記録 2026-12-05 — ask-antigravity-with-context でリポジトリを直接読ませる使い方 (#32)

## 目的

Codex 版の `-Cd <repo>` + read-only に相当する、信頼できるリポジトリを agy に直接読ませるコードレビューの使い方を、明示的に選んだときだけ使えるものとして用意する。方針は #32 の本文のとおり(既定はテキストで渡す方式のまま)。

wrapper にはすでに `-WorkDir` / `--workdir` があるので、コードは変えず、実測にもとづいて SKILL.md と README を整える。

## 実測(agy 1.5.22、Windows 11、wrapper 経由、`-WorkDir <使い捨てリポジトリ>`、Default モード、`--sandbox` あり、一時settingsの `permissions.allow` は空)

| 確かめたこと | 結果 |
|---|---|
| ワークスペース内のファイルを `read_file` で読む(パス指定) | 読めた |
| `.gitignore` の対象のファイルを読む | 読めた |
| `.git/config` を読む | 拒否(`read_file` の権限判定) |
| ワークスペース外のファイルを読む | 拒否 |
| ディレクトリを `read_file` で読む | エラー(ディレクトリはファイルではない) |
| 新規ファイルの作成(`write_file`) | 拒否 |
| シェルコマンド | 拒否(一覧の取得に `run_command` を使おうとして拒否された) |
| サブエージェント(`invoke_subagent`)経由の書き込み | 拒否 |
| `search_web` | 承認なしで使えた |
| 実行後の `git status --short` | 変化なし |
| ワークスペースの `.agents/hooks.json`、`AGENTS.md` | 読み込まれ、hooks は実行された(詳細は `2026-12-05-workspace-customizations.md`) |

- agy に使える tool を答えさせたところ、`read_file`、`write_file`、`edit_file`、`run_command`、`manage_task`、`update_steps`、`send_message`、`schedule`、`invoke_subagent`、`define_subagent`、`manage_subagents`、`search_web`、`run_workflow`、`swarm`、`ask_question` だった。#32 で確かめる予定だった `list_dir` / `grep_search` / `find_by_name` は無い(モデルの自己申告で、実行の記録とも矛盾しない)。
- 承認の要る tool が一度拒否されると、それまでの `read_file` が成功していても、回答は空になり wrapper は失敗を返した(シェルコマンド、ワークスペース外、`.git/config` の 3 例)。
- 試験ではプロンプトでパスを渡したファイルだけを読ませた。権限の判定はパスで行われ(拒否のメッセージもパス単位)、プロンプトでの列挙とは関係しないので、列挙していないファイルも読めると判断した。
- `run_workflow`、`swarm`、`schedule`、既存ファイルの `edit_file` は試していない。`.git/` 配下で試したのは `config` だけ。ワークスペースの外で試したのは、このリポジトリの README だけ。

## 決めたこと

- コードは変えない。`-AgentMode` を accept-edits にするとリポジトリへ書き込めるが、wrapper は implement と共用なので wrapper では拒否せず、SKILL.md で禁止する。
- `search_web` は wrapper の一時settingsの `deny` で止められる可能性がある(コマンドでは `deny` が優先されることを #34 で実測。`search_web` では未測定)が、Web 検索が役立つレビューもあるため wrapper では止めない。
- 読ませるファイルは、コンテキストに相対パスで列挙する。拒否で回答全体が失われるので、プロンプトで操作を `read_file` に限る。
- hooks・plugins・MCP の設定があれば、誰のリポジトリかに関わらず実行の前に止まり、許可を求める。implement(自分のリポジトリなら伝えて進む)より厳しくした。この使い方はレビューのためのもので、コマンドが動くことは想定外だから。
- 秘密情報は、事前に `git status --short --ignored` と `.env*`・鍵らしいファイルを確かめ、見つかればテキストで渡す方式を提案する。agy は列挙外のファイルも読め、プロンプトの指示に強制力がないため。
- `search_web` は、プロンプトで既定では禁止し、ユーザーが Web 検索を求めたときだけ外す。
- 実行の前後で `HEAD`、`git status --short --ignored`、`git diff HEAD --binary` のハッシュを比べる(作業中のファイルのさらなる書き換えも検出するため)。実行前からある未追跡のファイルや `.gitignore` の対象のファイルの中身の変更などは検出できない。
- 拒否で回答が空になったら、原因を直して 1 回だけ再実行し、だめならテキストで渡す方式へ切り替えるかを確かめる。既存の「tool を使わずに答える」での再実行はこの使い方では使わない。

## 変更

- `ask-antigravity-with-context` の SKILL.md(.claude 版と .agents 版)に「リポジトリを直接読ませる(既定では使わない)」節を追加。カスタマイズの説明に `-WorkDir` のときの例外を追記。
- README の使用例に「リポジトリを直接読ませる」節(実測の表と注意)を追加。ask 系の説明に `-WorkDir` のときの例外を追記。

## レビュー

| 回 | 相手 | 結果 | 対応 |
|---|---|---|---|
| 1 | agy(仕様) | Critical 2 / Major 4 / Minor 4 / Nit 2 | Critical: hooks などがあれば常に止まって許可を求める、秘密情報の事前確認と `search_web` の既定禁止。Major: 実測とドキュメント由来を書き分け未測定の tool も禁止に含める、手順 5 との矛盾と再試行の上限、前後比較を HEAD・ignored・差分ハッシュに広げ限界を明記、明示の指示の例と非該当例・ルートを渡すこと・一時ファイルをリポジトリ外に置くこと。Minor: README の参照方向、表の書き方、プロンプトの指示を 1 か所に、実ファイルで確かめること。Nit: 「確認した範囲では」。 |
| 2 | agy(仕様) | Critical 0 / Major 4 / Minor 3 / Nit 2 | Major: opt-in を具体的なオプション名で書く、拒否の原因の例を実測に揃える、前後比較で検出できない範囲に未追跡ファイルなどを足す、秘密情報の確認を無視されたディレクトリの中まで広げる。Minor: 手順 5 からの参照を再実行に限る、失敗時も前後比較する、`AGENTS.md` の食い違いで止まる、カスタマイズはリポジトリ全体から探す、実測の書き方を揃える。Nit: 括弧を分ける、`--workdir` を併記。 |
| 3 | agy(仕様) | Critical 0 / Major 0 / Minor 1 | Minor: 再実行の前に前後比較で変化がないことを確かめる、を追記。収束。 |
| PR | agy(本体) | LGTM、Nit 2 | 確認対象に `.agents/rules/`・`rules.json`・`skills.json`・`plugins.json` を追加(agy のドキュメントで確認。指摘のうち `sidecars.json` はドキュメントに見当たらないので入れていない)。拒否の確かめ方を `error=` を含む `tool=` 行に広げた。 |
