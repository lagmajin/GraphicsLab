# 2D MLS-MPM で砂を比較する

[計算済みの比較レポート](../../docs/sand/friction-study.zip)を展開し、friction.html をブラウザーで開く。オフラインで再生できる。まずは 2 秒前後で止め、幅と平均速度を切り替える。CSV は 4 条件 × 720 コマ。

![12 秒後の砂柱の幅と全時間の推移](../../docs/sand/mpm-study.png)

## 条件を一つだけ変える

リポジトリ直下で Python 3.11 以降と WebGPU 対応環境を使う。比較だけなら Windows のアプリのビルドは不要。

```powershell
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/compare.py --scene column --name friction --sweep friction 0.39 0.55 0.61 0.78
```

乾砂の既定値から指定した項目だけを変え、順に計算する。指定できるのは friction、cohesion、floor、gravity、dome 専用の radius。シーンは column（既定）、pour、dome、jets。値は 2～4 個。上の例では約 365 MiB の軌道を build/friction-1.mpm から friction-4.mpm に保存する。同名の軌道があれば計算前に停止するため、再実行時は保存名を変える。

## 既存の軌道を比較する

```powershell
python tools/mpm/compare.py friction-1 friction-3 --name pair
```

同じシーンの MPM2 キャッシュを使う。build/pair.html と build/pair.csv を生成し、同名のレポートは更新する。実験室の比較ボタンは comparison.html と comparison.csv を使う。MPM2 にソルバーの版は記録されないので、条件を切り分けるには同じ版で作った軌道を選ぶ。

- 図は 240 × 112 セルの物質点数を 0、1、2、3 以上の 4 段階で示す。奥行き表示や粉塵の影響は含まない。
- 幅は横位置の 99 百分位と 1 百分位の差、高さは床からの 99 百分位。全体の外接寸法とは異なる。平均速度は全物質点の速さの算術平均。注砂中は空中の粒も含む。
- 左右の位置制限から 1.5 セル以内に物質点があれば注意を表示する。接触力の測定ではない。
- 例は 8,192 点、床摩擦 0.8、粘着力 0、重力 0.018、乱数シード 731。12 秒後の幅は順に 225.14、166.81、150.72、117.27 セル。最初の条件は壁の影響を受けうる。実砂の物性値への換算はしていない。

## 実装と検証

シーンと設定は scenes.py、発生と計算の制御は bake.py、格子への転送・応力更新・粒子への転送は sand.wgsl にある。[物理モデルと近似](../../REFERENCE.md#2d-mls-mpm-replay)を参照。

```powershell
python tools/mpm/test_compare.py
python tools/mpm/test_scenes.py --gpu
python tools/mpm/check.py friction-1 friction-2 friction-3 friction-4
```
