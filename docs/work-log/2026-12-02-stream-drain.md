# 作業記録 2026-12-02 — ストリームの読み取りに上限を付ける(#31)

## 目的

Issue [#31](https://github.com/Yumeno/add_antigravitycli/issues/31) の対応。sh 版 wrapper は agy の stream-json を `agy | パーサ` のパイプで読み、パーサは EOF まで終わらない。agy の子孫プロセスが出力の出口を引き継いで生き残ると、wrapper が終わらない。PowerShell 版も、agy の終了後に stdout を期限いっぱいまで待ち、stderr は期限なしで待っていた。

## 体制

- 調査・設計・実測・work-log: Opus 5.5(メインループ)
- 方針案のレビュー: agy(仕様)、Codex gpt-5.6-terra(実コードとの突き合わせ)
- 実装(wrapper 両版、fake agy、テスト、README): Sonnet サブエージェント

## 方針の決定

### 初案と、レビューでの修正

初案は3つ。A: パーサが自分で読むのをやめる。B: プロセスツリーごと止める。C: PowerShell 版の待ちに上限を付ける。

- agy の指摘
  - Windows には SIGPIPE が無いので、result の直後にパイプを閉じると、agy が 141 以外の非 0 で終わり得る
  - Windows のネイティブ Python では、ブロッキングの `readline()` を中断できない
  - `taskkill /T` は親が死んだ後では子孫をたどれない
  - Linux / macOS では、GNU `timeout` が既にプロセスグループごと止める
  - PowerShell 版の stderr は永久に詰まり得る
- Codex の指摘(実コードを確認)
  - パーサの終了コード 2 は、既に「JSON が一つも無い」の意味で使われている(Critical)
  - `timeout` コマンドが無い環境では、パイプの左側が必ず終わるとは言えない
  - result の後の成功判定を明示すべき
  - B は agy の PID を取る構造が無いので、作り直しが前提
  - 実測で子孫プロセスが見えなくても、B が不要とは言えない
- agy の Critical「A だけでは左側が終わらない」は、Codex の指摘を受けて「`timeout` が無い環境に限り成り立つ」と整理した

### 実測(agy 1.5.21、Windows 11)

PowerShell 版 wrapper で agy を動かし、子孫プロセスを 1 秒ごとに記録した。

| 試行 | agy の子孫 | wrapper 終了 20 秒後の生存 |
|---|---|---|
| 普通の質問(exit 0) | conhost.exe のみ | なし |
| 8 秒で打ち切り(exit 2) | conhost.exe のみ | なし |

ツールを使わない実行では、出口を握ったまま残る子孫は作られなかった。B は今回は見送り、#31 に未対応として残す(不要とは結論しない)。

### 確定した方針

- A'(sh 版、python / node の両パーサ)
  - 読み取りを中断できる作りにする。python は読み取りを別スレッドで行い、node はタイマーを使う
  - result を受け取っていない場合: 起動から「親側の期限 + 5 秒」で打ち切る。新しい終了コード 5 で終わり、wrapper はタイムアウト(exit 2)にする
  - result を受け取った場合: すぐには閉じない。`min(親側の期限 + 5 秒, result 受信 + 猶予)` まで EOF を待ってから打ち切り、印を残す。wrapper は agy の終了コードではなく、result の内容で成否を判定する
- C(PowerShell 版): agy の終了後は、stdout と stderr の残りの読み取りを短い猶予(既定 5 秒)で打ち切る
- やらないこと: プロセスツリーの停止(B)、`timeout` コマンドが無い環境でのパイプ左側の監視

## 実装

### sh 版(`scripts/antigravity-wrapper.sh`)
- python パーサは読み取りを別スレッドに分け、キュー経由で受け取る。期限が来たら、キューにある分だけ処理して `os._exit` で抜ける(期限の後に届くデータで期限を延ばさない)
- node パーサはタイマーで抜ける。2^31-1 ms を超える待ちは分割して再スケジュールする
- 期限は 2 系統
  - result を受け取っていない: 起動から「親側の期限 + 5 秒」で打ち切る。パーサは新しい終了コード 5 で終わり、wrapper はタイムアウト(exit 2)にする
  - result を受け取った: `min(親側の期限 + 5 秒, result 受信 + 猶予)` まで EOF を待ち、過ぎたら打ち切って印(`.drained`)を残す
- 印があるときの判定
  - `AGY_ERROR:` 行がない: agy の終了コードを 0 とみなし、result の内容だけで判定する。Windows のパイプ切断や、親の timeout に終了処理中を止められた場合が該当する
  - `AGY_ERROR:` 行がある: agy の終了コードが 0 を含めて何であっても 3 とみなし、reason で分類する。print_timeout なら exit 2(部分応答を先に出す)、それ以外は exit 3 と詳細
  - いずれの場合も、診断行 `ANTIGRAVITY: stream drain cut after result (agy exit N)` を出す
- `cleanup()` は、削除に失敗しても後続の削除を続ける
- 情報行に `drain_grace=` を追加

### PowerShell 版(`scripts/antigravity-wrapper.ps1`)
- stdout は 1 回の待ちを短く区切り、毎回 agy の終了を確認する。終了後は猶予(既定 5 秒、`ANTIGRAVITY_WRAPPER_EXIT_DRAIN_GRACE`)の間だけ残りを読み、猶予の後は新しい読み取りを始めない
- stderr は `ReadToEndAsync` をやめ、チャンク単位で読んでためる。1 回の処理は 1 チャンクだけ。猶予の後は新しい読み取りを始めない。末尾 約 1MB だけを保持する(`AGY_ERROR` は末尾に出るため)。打ち切っても、それまでに読めた分(`AGY_ERROR` を含む)を分類に使う
- 親側の期限に達した時点で agy が終了していれば、保留中・完了済みの読み取りを回収してから打ち切る
- result を受け取った後に agy 本体が終わらず、親側の期限で止めた場合は、sh 版と同じく result の内容で判定する
- stdout / stderr を打ち切った場合、または強制終了した場合に `AGY_ERROR:` 行があれば、終了コードを 3 とみなして分類する(sh 版と同じ規則)
- 期限の計算は `[double]` で行う(極端に大きい `-Timeout` での桁あふれを防ぐ)

### やらなかったこと(README に制約として記載)
- プロセスツリーの停止(#31 の案 B)。残った子孫プロセス自体は止めない
- PowerShell 版では、agy とその子孫が wrapper 自身の stdout / stderr のハンドルも引き継ぐ。そのため、wrapper の出力をパイプで受ける呼び出し側は、wrapper の終了後も、残った子孫が終わるまで待たされ得る(既存の制約。直すにはプロセスツリーの停止が必要)
- `timeout` / `gtimeout` が無い環境(macOS の標準環境など)では、パーサは期限で抜けるが、wrapper の終了は agy 自身の print-timeout に頼る

## テスト

fake agy に、出口を握る子孫を残すモードを追加した。子孫の種類は、stdout を握る、stderr を握る、両方を握る、書き続ける、改行なしで大量に書く。ほかに、result の後に agy 本体が居座るモードと、`AGY_ERROR` を出して終了コードを上書きするモードも足した。sh 版は python / node の両パーサで実行する。

最終結果: test-wrapper ps1 68/68、sh 70/70。test-implement / verify / artifact / install-* / skill-bundles もすべて PASS(Sonnet 報告、メインループで ps1 の implement / verify を再実行)。

**修正前のコードで失敗(または期限超過)することを、新しいテストごとに確認した。** ただし、次の 2 件は修正前でも通ってしまい、退行を検出できていない。修正は構造で保証している(期限の後は新しい読み取りを始めない)。
- sh 版の「子孫が書き続ける」: 書き込みの間隔にキューが空になる隙間があり、python の速い書き手のケースを再現できなかった
- ps1 版の「改行なしの大量書き込み」: この環境では読み取り側のほうが速く、完了済みの読み取りが連鎖する状況を作れなかった

## 実機 E2E(agy 1.5.21、各巡の修正後に毎回実施)

| 経路 | 通常の質問 | `--timeout 8` の打ち切り |
|---|---|---|
| sh(python パーサ) | exit 0、9〜14 秒 | exit 2、13〜14 秒 |
| sh(node パーサ) | exit 0、10〜13 秒 | exit 2、13 秒 |
| PowerShell | exit 0、7〜14 秒 | exit 2、12〜13 秒 |

通常の実行では、打ち切りの診断行は出なかった(普段の動作に影響しない)。

## レビュー(Codex gpt-5.6-terra / agy、3 巡 + 最終確認)

| 巡 | Codex | agy | 主な内容 |
|---|---|---|---|
| 1 | Major 4 | Major 2 | ps1 の stdout の打ち切りが厳密でない / stderr の一括読みで `AGY_ERROR` を失う / `AGY_ERROR` が 124・137・141 で誤分類される / node タイマーの桁あふれ / 後始末の中断 / sh 版と ps1 版の差 |
| 2 | Major 2 | Major 2 | ps1 の stderr の読み取りループが高速な書き手で止まらない(両者) / `AGY_ERROR` の正規化漏れ(sh の exit 0、ps1 の強制終了後) |
| 3 | Major 1 | Major 0 | ps1 の正規化が強制終了の場合だけ |
| 最終 | Major 0 | — | 3 巡目の修正の確認 |

- 不採用・保留にしたもの
  - 非 0 終了で `status:"TIMEOUT"` を返すケース(UNSURE)
  - result なしで終了コード 0 の場合の、sh 版と ps1 版の結果の違い(方式の違いとして README に記載)
  - 1MB の末尾保持で、大量の stderr に `AGY_ERROR` が押し出され得ること(メモリ上限とのトレードオフ)
- 1 巡目に二者が独立に同じ箇所を指摘したのは 3 件、2 巡目は 1 件。そこは確度が高いものとして優先した
- agy のレビューは、#32 で提案中の使い方(作業場所をこのリポジトリにして読み取り専用で開放し、差分は `-ContextFile` で渡す)で実施した。agy は周辺のコードを `read_file` で自分で読んだ。書き込みは Default モードで拒否される。ただし、#31 のレビュー中は作業ツリーに実装中の変更があったため、agy が何も書いていないことを `git status` で個別には確かめていない(作業ツリーが clean な状態で確かめたのは、カプセル化の経緯を尋ねた 1 回だけ)
