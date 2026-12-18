# Odin 移行の引き継ぎ（2026-12-18）

対象は emaki の `migration/odin`、基準コミットは `af9e1bc6ed65`。移行作業と Riela の自動再開は利用者の指示で停止中。

## 保存時点

Vim ステータス表示、ツールバーの操作と描画、画像ページ、Riela の上限到達時の復旧処理を統合。復旧テスト 10 件が通過。ODIN-PARITY.md は Rust ソース 184 件中 99 件を確認済み。

## 次の作業

1. 残り 85 件を実装計画と突き合わせる。キャレットは caret-layout-probe を起点とし、巨大入力を CoreText に渡す旧 caret-layout のテストをそのまま戻さない。Gekko の一括位置取得を検証してから row-offsets で利用する。

2. 動画は video-host の直近レビュー指摘を解消し、video-settings の単独検証を統合する。検証スクリプトのテスト 13 件は成功。実装変更後の macOS 実再生、GPU 完了と解放、再レイアウト後の参照、Lean と Quint を再確認する。PDF、端末、長文、フォント、ワークスペース、ストリーム合成は並列作業分を個別に再検証する。

## GitHub に保存した作業

各ブランチは個別の作業ツリーのスナップショット。工程は最後に観測した位置で、承認を示さない。元のブランチが異なるため、一括マージは避ける。

| ブランチ | コミット | 元の HEAD | 最終観測工程 |
|---|---|---|---|
| `checkpoint/20261218/caret-layout` | `befbd96544b4` | `75142dffc44c` | implement |
| `checkpoint/20261218/caret-layout-probe` | `16a331edc09d` | `ec11395f960a` | implement |
| `checkpoint/20261218/font-resolution` | `6c5ae6e42d6e` | `529a71b1e9fa` | 個別作業 |
| `checkpoint/20261218/long-text` | `92432e764494` | `4587bcf5f1dc` | implement |
| `checkpoint/20261218/parity-audit` | `eb434a1b76b7` | `1d036c8a54d2` | verify |
| `checkpoint/20261218/pdf-bridge` | `6fb3aa2998a2` | `c10d296d035a` | verify |
| `checkpoint/20261218/row-offsets` | `40b945669444` | `40b945669444` | 個別作業 |
| `checkpoint/20261218/stream-composer` | `61ddf463dbbe` | `fa7a2cba4497` | verify |
| `checkpoint/20261218/verified-window` | `f78a9289ee72` | `f78a9289ee72` | 個別作業 |
| `checkpoint/20261218/video-host` | `f5bcf47ef443` | `c9416b99f9a6` | implement |
| `checkpoint/20261218/video-settings` | `8a6987fa576b` | `03cf2068b046` | 個別作業 |
| `checkpoint/20261218/workspace-host` | `8bc2cb57d640` | `a3a72e582778` | test |

再開時は対象ブランチを取得し、元の HEAD からの差分と統合先の変更を照合する。生成したログやセッション情報は含めていない。

## 再開時の検証

サブモジュールを固定コミットで初期化し、Odin dev-2026-12 で対象の検証と `mise run test` を行う。Raven の成果物は `raven home` で解決する。Lean と Quint の対象は実行結果を確認し、Neon の承認後に統合する。
