# 作業記録 2026-12-06 — git 実行ガードの記録対象を揃える (#43)

## 結論

implement helper(`antigravity-implement.sh` / `.ps1`)の git 実行ガードの記録対象を、add_codexcli のガード(Yumeno/add_codexcli#54)に揃えた。そのうえで、レビューで出た 2 点を追加した。

## 変更

sh / ps1 共通:

- `core.hooksPath` の指定先を、`.git/hooks` と同じように記録して比べる。対象は、ガードが解析するすべての config ファイル(`.git/config`、`config.worktree`、`include.path` / `includeIf.*.path` の読み込み先)に書かれた値すべて。どの値が有効になるかは評価しない。
  - `[core]` セクション(サブセクションなし)の `hooksPath` だけを対象にする。
  - 相対パスは作業ツリーの直下から、`~/` はホームディレクトリから解決する。
  - `%(prefix)/` で始まる値、`~/` 以外の `~` で始まる値(`~user/` など)、空の値は解決できないものとして止める。`~/` で、ホームディレクトリを表す環境変数がないときも同じ。値のない `hooksPath` は解析の失敗として止める。どちらも記録の失敗で、実行前から書かれていれば `[ANTIGRAVITY_GIT_GUARD_FAILED]`、終了コード 7 で agy を起動しない。agy の実行中に書き込まれた場合は、実行後の記録の失敗として終了コード 6 で止まる。
  - 指定先がまだ無いときは `missing` と記録する。後から作られたら変化として検出する。
- hooks のディレクトリ自体(`.git/hooks`、`core.hooksPath` の指定先)がリンクのとき、リンク先の文字列に加えて、リンク先の中身も記録する(キーはリンクのパスの下)。
- hooks のディレクトリの中にあるリンクは、リンク先の文字列に加えて、リンク先がファイルならその内容も記録する(add_codexcli#54 にはない。レビューでの追加)。リンク先がディレクトリのときは `dir` とだけ記録し、中へは入らない。リンク先が通常ファイルでもディレクトリでもないとき(FIFO など)、sh は開かずに `other` と記録する。ps1 にはこの区別がなく、開こうとして失敗すれば記録の失敗になる。

sh のみ:

- 通常ファイルの記録に、実行可否(`test -x` の結果)を加えた。hook に限らず、config ファイルなど、記録する通常ファイルすべてに付く。ps1 は記録しない(Windows には実行ビットがない)。Git Bash では、`chmod` で `test -x` の結果が変わらなかった(下のテストの SKIP)ので、この環境では実行可否の変化は記録に表れない。
- パスが絶対かどうかの判定を `guard_is_abs` にまとめ、ドライブ文字と UNC の形は Git Bash / Cygwin のときだけ絶対パスとして扱う(レビューでの追加。それ以外の OS では、git はこれらを相対パスとして扱う)。gitdir、commondir、include の解決も同じ関数を使う。

テスト用の偽 agy:

- `FAKE_AGY_CHMODX`(sh)を追加した。ディレクトリの作成を、ファイルの書き込みより先に行うようにした(sh / ps1)。

文書:

- README のガードの説明と、implement スキルの SKILL.md(`.claude` / `.agents`)を、上の動作に合わせた。

## 利用者への影響

`core.hooksPath` が作業ツリー内のディレクトリ(`.githooks/` など)を指しているリポジトリでは、そのディレクトリのファイルを追加・変更・削除する委任は、ガードで止まる(終了コード 6)。どの値が有効になるかは評価しないので、上書きされて使われていない値や、条件が成り立たない `includeIf` の読み込み先に書かれた値の指定先でも同じ。README に書いた。

## テスト

| スイート | 環境 | 結果 |
|---|---|---|
| test-implement.sh | Git Bash(bash 5.3、Windows 11) | 81/81。うち 2 件は SKIP(実行ビットのテスト、ドライブ文字の形を相対として扱うテスト) |
| test-implement.sh | WSL Ubuntu 24.04(bash 5.2) | 81/81。SKIP なし |
| test-implement.ps1 | Windows PowerShell 5.1 | OK。シンボリックリンクを `New-Item` で作る 3 か所は権限がなく SKIP(既存 2、新規 1)。ジャンクションと `mklink` を使うテストは実行された |

- 新しいテストのうち sh の 5 件(hooksPath 配下の追加・変更・後からの作成・解決できない値・include 経由)は、変更前の `antigravity-implement.sh` に差し替えると失敗することを確かめた。ps1 は、ガードの関数だけを読み込む小さなスクリプトで、変更前は検出 0 件、変更後は 2 件になることを確かめた(テスト一式を変更前のコードで動かしてはいない)。
- 実行ビットのテストは、WSL で、実行可否を記録しないよう書き換えたコピーでは失敗することを確かめた。
- `tools/sync-skill-scripts.ps1 -Check` は in sync。test-skill-bundles.ps1 は OK。
- テスト用の偽 agy を変えたので、wrapper のテストも実行した。test-wrapper.sh 84/84、test-wrapper.ps1 85/85。
- 本物の agy を使った確認はしていない(ガードは agy の前後でファイルを読むだけで、agy とのやり取りは変えていない)。

## レビュー

| 回 | 相手 | 結果 | 対応 |
|---|---|---|---|
| 1 | Codex(gpt-6-sol) | Critical 0 / Major 1 / Minor 2 | Major: sh がドライブ文字・UNC の形をどの OS でも絶対パスとして扱う → `guard_is_abs` で直し、テストを足した。Minor: 実行ビットの事前確認用ファイルを、対象と同じディレクトリに置く → 直した。Minor: Git Bash で Windows の絶対パスを受けたときのテストがない → 既存の絶対パスのテストが該当する(Git Bash では `git config` に渡したパスが Windows の形に変換されて保存される)ため、追加していない。 |
| 2 | Codex | Critical 0 / Major 1 / Minor 1 | Major: hooks のディレクトリの中の hook がリンクのとき、リンク先の内容を記録していない → sh / ps1 とも記録するようにし、テストを足した。Minor: sh では config ファイルの実行可否も記録される → そのまま(止まるのは agy がそのファイルの実行可否を変えたときだけ)。 |
| 3 | Codex | Critical 0 / Major 1 / Minor 1 | Major: リンク先のファイルを大きさの上限なくハッシュする → 変えていない(4 回目で取り下げ)。Minor: ps1 はリンク先の取得に失敗すると理由を区別せず `missing` と記録する → そのまま(既存の config のリンクと同じ扱い)。 |
| 4 | Codex | Critical 0 / Major 1 | 3 回目の Major は取り下げ(hooks 配下の通常ファイル、config、include 先はもともと全量をハッシュしている。hook 名で絞ると記録の範囲が狭まる)。新しい Major: ps1 で、hook のリンク先が名前付きパイプだと読み取りで止まり得る → 実測した(下記)。 |
| 5 | Codex | Critical 0 / Major 0 | 4 回目の Major は実測を受けて取り下げ。 |
| 仕様 1 | agy | Critical 0 / Major 3 / Minor 5 | いずれも文書の書き方。Major: 名前付きパイプの実測の範囲を超えた断定、解決できない `core.hooksPath` の終了コードを実行前の場合だけで書いていた、SKILL.md に実行後の記録の失敗(終了コード 6)が抜けていた → 直した。Minor: `~/` 以外の `~` で始まる値、実行可否の対象と Git Bash での扱い、sh と ps1 の細かな違い、README の接続の言葉、SKILL.md の対象の列挙 → 直した。 |
| 仕様 2 | agy | Critical 0 / Major 0 / Minor 3 | 言い回し 3 件 → 直した。 |

名前付きパイプの実測(Windows 11、Windows PowerShell 5.1、1 回): 名前付きパイプを作り、`mklink` でそこを指すリンクを作って `[IO.File]::Open` で開くと、待たされずに例外(「ファイルでないデバイス」)になった。このリンクに対して、`Get-Item` はコンテナでない項目を返し、`Test-Path` は True だった。`Get-Item` の属性には Device が付かなかったので、Device 属性での判定はできない。この結果からは、ガードはリンク先を開く処理まで進み、例外で記録の失敗になると見込まれるが、ガードの関数を通しては確かめていない。PowerShell 7 でも確かめていない。

## やらなかったこと

- `~/.gitconfig` などリポジトリの外の config にだけ書かれた `core.hooksPath` の記録(ガードはもともとリポジトリの外の config を読まない)。
- `.git` がファイルの worktree で `core.hooksPath` を使う組み合わせのテスト。
- hooks のディレクトリ自体が壊れたリンクのときの、sh と ps1 の動作の比較。sh はリンクの項目と、リンク先の中身として `missing` を記録する。ps1 にも同じ分岐はあるが、壊れたリンクでそこへ進むかは確かめていない。
- `C:hooks` のような、ドライブ文字だけが付いた相対パスの扱いの比較。ps1 は絶対パスとして、sh(Git Bash)は作業ツリーからの相対パスとして扱う。git がどう扱うかは確かめていない。
- macOS での実行。
