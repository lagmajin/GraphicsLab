# GraphicsLab — DX12 / Vulkan シェーディング・シミュレーション実験環境

[2D と薄層 3D の砂柱を比較する](tools/mpm/README.md#薄層-3d-の砂柱実験)　[薄層 3D の雪柱を計算する](tools/mpm/README.md#薄層-3d-の雪柱実験)　[高解像度 3D 雪 MPM](tools/mpm/README.md#高解像度-3d-雪-mpm)　[比較動画](https://shaderlab-sand-films.perfectmap4.chatgpt.site/#slab)

**[2D MLS-MPM 砂の実験室](#砂の実験室2d-mls-mpm)**　[比較実験の手順](tools/mpm/README.md)　[実験済みの HTML・CSV をダウンロード](docs/sand/friction-study.zip)

C++ を毎回書かなくていいように、裏側に小さなハーネス（Win32 + DX12 + Vulkan）を1回だけビルドし、
表向きは **HLSL ファイルを編集→保存で即ホットリロード** だけする実験環境。

同じ `VSMain` / `PSMain` の HLSL を `dxc` で
- DX12: DXIL にコンパイル
- Vulkan: SPIR-V にコンパイル (`-spirv`)

して両方で実行します。GLSL は書きません。

## 研究の重心

このリポジトリの重心は、**シェーディング**（PBR/BSDF、サンプリング/MIS、多重バウンス）、**ボリューム**（媒質モデル、デルタ/ヌル、in-scatter/transmittance、光経路/多重散乱）、**レイトレーシング**（パストレース、DXR/ソフトウェア、BVH、適応/デノイズ）、**物理カメラ**（薄レンズ/DOF、焦点/絞り/露出/シャッター）の4本柱です。28/30 は物理カメラ + 大気/フォグ + パストレースの参照実装、27 は DXR のオフライン経路追跡の参照です。砂/ヘッドランドのシミュレーションは、アセット/ボリューム/ジオメトリのデータソースとして使い、レンダラの中核と分離します。汎用シーン/アセットパイプラインはこれらを支える基盤で、`docs/generic-renderer.md` と `scenes/` に段階を置いています。

## ビルド（初回だけ）

前提: Visual Studio 2022/2026 (C++ workload), Vulkan SDK (`C:\VulkanSDK\1.4.341.1` 導入済みを確認)

```powershell
cd J:\dev\ShaderLab
.\build.ps1
```

## 起動

```powershell
.\run_dx12.ps1                      # DX12 で shaders\main.hlsl
.\run_vulkan.ps1                    # Vulkan で同じファイル
.\run_dx12.ps1 shaders\examples\02_raymarch.hlsl
```

## 使い方

- `shaders\main.hlsl` を好きなエディタで編集して保存 → 数百msで再コンパイル＆反映（失敗時は古い画像のまま、タイトルにエラー表示、` .shader_errors.txt` にログ）
- フルスクリーントライアングル方式なので、頂点バッファなし。レイマーチ/ポストプロセス/ライティング実験は全部 PS で完結します
- 操作:
  - マウスドラッグ: `iTweakA.xy`
  - マウス位置: `iMouse.xy` (0..1, 下が原点)
  - `W/A/S/D/Q/E` 長押し: `iTweakB.xyz` を加減
  - `Space`: 時間ポーズ, `R`: リセット, `F`: フルスクリーン, `Esc`: 終了

### ヘッドレスキャプチャ

`--headless` はウィンドウを表示せず、最終フレームを PNG に書き出します。`--frames=N` で N フレーム描画してから保存（1 フレーム目は未成熟なことがあるため最低 2 に丸めます）、`--width`/`--height` は DIP サイズ、`--ss` はヘッドレスの倍率（既定 2）です。Vulkan のヘッドレスは非表示ウィンドウの表面上限にクランプされるため、DX12 と比較するときは両方で同じ `--frames` と同じ `--width/--height/--ss` を指定してください（`capture_headless.ps1` の `-Width/-Height/-SS` がこの引数を渡します）。

```powershell
.\capture_headless.ps1 -Shader "shaders\examples\28_cinematic.hlsl" -Frames 2 -Width 500 -Height 250 -SS 1 -Out captures\cine.png
```

#### パストレース版 (`--path`)

`--path` を付けると、指定した 28 のシーン/カメラを `30_path_cinematic.hlsl` のソフトウェアパストレースで描き直します。128 spp/画素、最大8バウンス、太陽円盤の NEE、GGX/拡散の BSDF サンプリング、ロシアンルーレット、大気の環境と太陽円盤（NEE/一次レイ。反射経路の環境では二重計上を避けて円盤を除外）、高さフォグのボリューム輸送（カメラレイの in-scatter と、光/バウンス区間の解析 transmittance）を含みます。ヘッドレスの静止画向けで、対話モードでは1フレームあたりの負荷が非常に大きいため、28 のリアルタイム表示と使い分けてください。

```powershell
.\capture_headless.ps1 -Path -Shader "shaders\examples\28_cinematic.hlsl" -Frames 1 -Width 900 -Height 560 -SS 1 -Out captures\path.png
```

低 spp のヘッドレス静止画を手早く均すための CPU バイラテラルフィルタの試作が `tools/denoise.cpp` と `tools/denoise.ps1` にあります。`tools/denoise.exe` は `cl /std:c++17 /EHsc tools\denoise.cpp /Fe:tools\denoise.exe` でビルドし、`.\tools\denoise.ps1 -In captures\path.png -Out captures\path-dn.png -Radius 3 -SigmaColor 0.10` のように使います（実行ファイルと `.obj` はリポジトリに含めません）。

現状の限界: デノイザ/適応サンプリング/時間蓄積なし。ボリュームはカメラレイの in-scatter と光/バウンスの transmittance で、光経路の in-scatter・多重散乱・モーションブラー・DXR は未対応。フォグの濃さ/露出は `PATH_GAIN` と `MIST_*` で調整する。Arnold/Karma 相当にするには、次はデノイズ/時間蓄積、光経路のボリューム輸送、28 内のモード化が残ります。

## ユニフォーム (common.hlsl)

```hlsl
cbuffer Params : register(b0) {
  float4 iTime;       // x = 秒、砂漠では y = 砂煙あり
  float4 iResolution; // xy = 画面px、zw = 接写範囲の幅と高さ
  float4 iMouse;      // xy = 0..1、zw = 接写範囲の左下
  float4 iTweakA;     // ドラッグ量
  float4 iTweakB;     // WASD/QE, w=ポーズ中1
  float4 iSandGrid;   // xy = グリッド寸法、zw = 砂山頂点
};
```

`screenUV(pos)` でアスペクト補正済みUVが得られます。`VSMain` は common.hlsl に入っているので
書くのは `PSMain` だけでOKです（自前VSが必要なら上書き可）。

## 例

- `shaders/examples/01_waves.hlsl` — 波＋リング
- `shaders/examples/02_raymarch.hlsl` — SDFレイマーチ (torus+sphere), ドラッグで回転
- `shaders/main.hlsl`（`examples/28_cinematic.hlsl`）— 物理カメラ・大気散乱・ゴッドレイ・ブルームの夕景デモ
- `shaders/examples/29_studio.hlsl` — 銅とガラスの球のスタジオシーン
- `shaders/examples/30_path_cinematic.hlsl` — 28 のパストレース版（多重バウンス GI、太陽円盤のソフトシャドウ、128 spp の静止画）
- `shaders/examples/31_generic_path.hlsl` — JSON 生成シーン + PBR/point/ambient + 大気/高さフォグ + 誘電体透過（ガラス/水）+ 解析的波面の海の汎用パストレース（プロトタイプ）

### 汎用レンダラ/シーン

`docs/generic-renderer.md` に、シーンとレンダラを分離するアーキテクチャ（アセット/シーン記述、プロセッサ、GPU レンダラ、アプリ、検証）と実装段階を書いています。`scenes/still_life.json` はスキーマの例、`tools/validate_scene.ps1` は JSON のバリデータ（`.\tools\validate_scene.ps1` で実行）、`tools/gen_scene.ps1` は JSON から HLSL のシーン定数を生成します。プロトタイプとして `31_generic_path.hlsl` が生成済みインクルードを読み、sphere/box/plane/ocean/mesh + PBR + 誘電体透過（transmission/ior/Beer-Lambert 吸収）+ sun/point/ambient + atmosphere + height fog のパストレースを実行します（DX12/Vulkan 1103×641 で差 0.532）。本番のローダ/シーンバッファ/BVH/メッシュ取り込み/面積ライト/ボリュームの多重散乱は後続で、コード生成はプロトタイプに限定します。

#### 汎用パストレース (31)

```powershell
.\tools\gen_scene.ps1 -Scene scenes\still_life.json -Out shaders\examples\scene_generated.hlsl
.\capture_headless.ps1 -Shader "shaders\examples\31_generic_path.hlsl" -Frames 1 -Width 900 -Height 560 -SS 1 -Out captures\generic.png
```

31 は PBR 材質、太陽の円盤 NEE（4 標本）、点光（inverse-square + 影）、ambient、大気の空、高さフォグ（カメラ in-scatter + 光/バウンスの解析 transmittance）、128 spp/12 バウンス。オブジェクトにメッシュ/UV/テクスチャ、面積ライト、光経路のボリューム in-scatter/多重散乱、デノイズ/時間蓄積は未実装。生成物は再生成が必要なので、JSON を編集したら `gen_scene.ps1` を再実行してください。

材質は JSON のインライン値のほか、`"materialx": "materials/copper.mtlx"` で MaterialX の `standard_surface` / `open_pbr_surface` / `gltf_pbr` を参照できます（パスはシーン JSON からの相対。定数と `constant`/`multiply`/`add`/`mix`/`clamp`/`convert` のノードグラフに対応、未対応入力は警告）。例は `scenes/mtlx_still_life.json`、変換ツールは `tools/mtlx_material.ps1`、MaterialX と Filament の参照整理は [docs/materialx-filament.md](docs/materialx-filament.md) を参照してください。

```powershell
.\tools\validate_scene.ps1 -Path scenes\mtlx_still_life.json
.\tools\gen_scene.ps1 -Scene scenes\mtlx_still_life.json -Out shaders\examples\scene_generated.hlsl
```

31 は glTF 2.0 の三角形メッシュにも対応しています。`scenes/gltf_still_life.json` は柱を `scenes/assets/cube.gltf` に置き換えた例で、`tools/gltf_mesh.ps1` が `.gltf` の三角形・ノード変換（TRS/matrix）・法線を読み、`gen_scene.ps1` が三角形と BVH を `scene_generated.bin` に書き出し、`31` が StructuredBuffer（t5/t6）経由の BVH 走査で交差します（`.glb`、UV/テクスチャ、スキニング、アニメーション、glTF 材質の自動取り込みは未対応。材質はシーン JSON 側で指定）。三角形・BVH はシェーダー定数ではなく GPU バッファなので 64 KB の静的定数上限はありません（数千三角形まで確認済み）。

```powershell
.\tools\validate_scene.ps1 -Path scenes\gltf_still_life.json
.\tools\gen_scene.ps1 -Scene scenes\gltf_still_life.json -Out shaders\examples\scene_generated.hlsl
```

複雑なテストシーンは `scenes/complex_showcase.json`（15 オブジェクト、約 2.7 万三角形）です。`tools/make_complex_scene.ps1` がトーラス・トーラスノット・球・シリンダーの glTF を `scenes/assets/` に生成し、金属/セラミック/発光/MaterialX の材質、3 灯（太陽 + 色付き点光 2 つ）+ ambient、高さフォグ、DOF 付きカメラで構成しています。BVH・StructuredBuffer・大規模メッシュ経路の回帰確認に使えます。

```powershell
.\tools\make_complex_scene.ps1
.\tools\validate_scene.ps1 -Path scenes\complex_showcase.json
.\tools\gen_scene.ps1 -Scene scenes\complex_showcase.json -Out shaders\examples\scene_generated.hlsl
```

水のテストシーンは `scenes/water_showcase.json` です。`tools/make_water_scene.ps1` がガラスコップと水の閉じたメッシュ（glTF、512/1664 三角形、水面は壁際で数 mm 立ち上がるメニスカス付き）を `scenes/assets/` に生成し、`ocean` プリミティブ（解析的な方向波の法線で水面を撹拌）、海底、低い太陽の大気散乱（オゾン吸収 + 簡易多重散乱）、手続き型の雲層、高さフォグ、DOF 付きカメラで構成します。材質の任意フィールド `transmission`（0..1）、`ior`、`absorption`（1/m、内部での Beer-Lambert 吸収）でガラス/水を誘電体としてパストレースし（影レイは誘電体を屈折させて通し、コースティクスは屈折影レイ + フォトンマップ + Voronoi エッジ近似）、水中の気泡、`pattern`（wood/sand/stone）でテクスチャなしプリミティブに手続き型の表面ディテールを足せます。メッシュの `TEXCOORD_0`、`-Aov` のデバッグ出力（コースティクス/法線/深度/アルベド）と `tools/denoise.ps1` の AOV ガイド付きデノイズ、`-Atlas` で渡す画像テクスチャ（`textureScale`/`textureMaps` 付き材質、カラー/法線/ラフネスをレイヤー化）にも対応しています。材質の `subsurface`（1/m）は不透明材質をランダムウォークの内部散乱として扱い、`scenes/sss_demo.json`（ワックス/翡翠/大理石球）で確認できます。

```powershell
.\tools\make_water_scene.ps1
.\tools\validate_scene.ps1 -Path scenes\water_showcase.json
.\tools\gen_scene.ps1 -Scene scenes\water_showcase.json -Out shaders\examples\scene_generated.hlsl
.\capture_headless.ps1 -Shader "shaders\examples\31_generic_path.hlsl" -Frames 1 -Width 480 -Height 300 -SS 1 -Out captures\water_showcase.png
```

## 共通シェーダーライブラリ (`shaders/lib/`)

物理カメラ（薄レンズ被写界深度・EV100露出）、Rayleigh/Mie大気散乱、ボリューメトリック光条とスクリーンスペースのゴッドレイ、ブルーム、ACESトーンマップなどのポスト処理を、DXIL/SPIR-V両対応の再利用可能な `.hlsli` としてまとめています。関数一覧と組み込み手順は [shaders/lib/README.md](shaders/lib/README.md)、C++側の対応定数は `include/shaderlab/render_settings.h` を参照してください。

デフォルトの `shaders/main.hlsl` はこれらを組み合わせたデモです。ドラッグでカメラ、`W/A/S/D` で太陽の方位・高度、`Q/E` で露出補正を操作できます。

## 砂シミュ着色モード (`--sand`)

### 平らな床に注ぐ

![砂の堆積](docs/sand/studio-sweep.png)

```powershell
.\build.ps1
.\run_sand_vulkan.ps1 -Studio
# DX12 の場合
.\run_sand_dx12.ps1 -Studio
```

スタジオでは、シミュレーションの1粒を描画時に36個の細粒に分けます。細粒は色や大きさが異なり、堆積の衝突判定は元の粒ごとに行います。衝撃で飛び出す一部の細粒には、個別に跳ね返りと転がりを計算します。描画負荷は砂の量に応じて増えます。

空の床に約5.8秒間注ぎます。注ぎ口が左から右へ移動して少し戻り、低い尾根と高い峰が残ります。接写では、着地直後の薄い砂煙と床を転がる粒を観察できます。砂山本体はセルオートマトンで、着地や斜面の崩れで飛び出す粒には粒同士の接触と摩擦を計算します。石英の反射は粒の向きと光源に応じて変化します。砂漠用の `03_sand.hlsl` で使用します。

- `L` で主光源を左右に切り替えます。`Space` で一時停止してから切り替えると同じ粒の配置で影を比較できます。
- `C` で着地点を拡大、`R` で空の床から再生します。`-Studio -Pour` なら供給を続けます。砂山が画面を越える前に `P` で止められます。
- 床の高さは `iTime.z` で渡します。平地以外ではゼロです。自動再生では光を固定し、`A/D` と `W/S` で位置を調整できます。

### 砂と雪の実験室（2D MLS-MPM）

![同じ砂柱の崩落開始から約1.3秒後。左は乾砂、右は湿砂](docs/sand/mpm-columns.png)

左が乾砂、右が湿砂です。どちらも同じ位置に置いた 8,192 個の物質点を重力で崩しています。雪は新雪、圧雪、湿雪の 3 種類を選べます。

Windows のリポジトリ直下で次を実行します。Python 3.11 以降、Tkinter、WebGPU が必要です。

```powershell
.\build.ps1
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/lab.py
```

![砂の実験室の操作画面](docs/sand/mpm-lab.png)

シーンと砂質を選び、必要に応じてスライダーを調整します。
「軌道を計算して保存」が終わったら、Vulkan か DX12 を選んで「選択した軌道を再生」を押します。
条件を変えて比べるときは、保存名を変えると前の軌道も残せます。1 本あたり約 74～91 MiB です。
同一シーンの保存済み軌道を 2 本選び、「2 条件をブラウザーで比較」で時刻を揃えて観察できます。
[最大 4 条件の一括計算と計測方法](tools/mpm/README.md)も参照してください。

| シーン | 内容 |
|---|---|
| `pour` | 動く注ぎ口から平らな床に注ぐ |
| `column` | 幅 32、高さ 64 の砂柱を崩す |
| `dome` | 半円の障害物に注ぎ、左右に分かれる流れを見る |
| `jets` | 斜めに向かい合う 2 本の流れを空中で合流させる |

| 砂質 | 内部摩擦 | 粘着力 | 床の摩擦 |
|---|---:|---:|---:|
| 乾砂 `dry` | 0.61 | 0 | 0.80 |
| さらさらした砂 `loose` | 0.39 | 0 | 0.45 |
| 角ばった砂 `angular` | 0.78 | 0 | 0.95 |
| 湿砂 `damp` | 0.68 | 0.09 | 0.90 |

| 雪質 | 床の摩擦 | 剛性 μ | 体積弾性 λ | 圧縮限界 | 引張限界 |
|---|---:|---:|---:|---:|---:|
| 新雪 `powder` | 0.65 | 8 | 16 | 0.060 | 0.020 |
| 圧雪 `packed` | 0.85 | 12 | 24 | 0.045 | 0.015 |
| 湿雪 `wet` | 0.85 | 10 | 20 | 0.050 | 0.015 |

値はグリッドとフレームを基準にした実験用です。湿砂は粘着力、反射、色、砂塵量の変化で近似します。
水の浸透や排水、個々の粒の形状は計算しません。角ばった砂は摩擦を強めています。
MPM では圧力と層同士のずれ方に応じて内部摩擦を変える μ(I) 則を使います。
表の内部摩擦は基準値です。[論文と実装の違い](REFERENCE.md#rate-dependent-granular-friction)も参照してください。
雪は固定コリオテーション弾性と特異値のクランプによる塑性流動で計算します。
圧縮と引張の限界を超えると塑性変形し、雪の塊は崩れながら形を保ちます。
高解像度 3D の別実験では、さらに圧縮硬化・引張軟化、球の障害物との衝突、Surface Nets による表面メッシュ表示、雪煙の点を使います。
再生では雪を白い粒として描き、砂の鉱物色や風紋は使いません。
静止時の微動を抑える処理も含め、既存のシーンに反映するには同じ条件で `bake.py` を再実行してください。

再生中は左右キーで一時停止して 1 コマずつ前後に移動できます。`Shift` 併用で 30 コマ、
`Home` と `End` で最初と最後に移動します。`1`、`2`、`3` で 0.25 倍、0.5 倍、等速に切り替えます。

#### コマンドで条件を指定する

```powershell
python tools/mpm/bake.py --scene column --material damp
python tools/mpm/bake.py --scene column --material powder --name snow-column
python tools/mpm/bake.py --scene dome --material angular --radius 24 --gravity 0.015 --name arch
python tools/mpm/check.py column-damp snow-column arch
.\run_sand_vulkan.ps1 -Clip column-damp
.\run_sand_dx12.ps1 -Clip arch
```

`--friction`、`--cohesion`、`--floor` で砂質の初期値を個別に変更できます。
雪では `--mu`、`--lambda`、`--compression`、`--tension` も変更できます。
`--radius` は半円のシーン専用です。範囲は `python tools/mpm/bake.py --help` で確認できます。
保存先は `build/<保存名>.mpm` です。同名で再計算すると置き換わります。
落下中の粒の偏りを減らした放出方法を使うには、軌道を再計算してください。
引数なしの計算は従来の `studio.mpm` を更新します。以前の MPM1 と MPM2 形式も読み込めます。
雪の軌道は MPM3 形式で保存し、材料モデルと雪の設定を記録します。

`python tools/mpm/test_scenes.py --gpu` で全 16 通りの最初の 2 フレームを検査できます。
`check.py` は保存済みの全フレームを検査し、最終的な砂の広がりと高さを出力します。
幅は左右 1% ずつを除いた物質点の分布、高さは床から最も高い物質点までの距離です。

#### 従来の注砂シーンを再生する

![投入開始から5秒後の接写。左が従来のCA版、右がMLS-MPM版](docs/sand/mpm-comparison.png)

左が従来の CA 版、右が MLS-MPM 版です。どちらも投入開始から 5 秒後の着地点を切り出しています。

Windows のリポジトリ直下で実行します。Python 3.11 以降と WebGPU の計算シェーダーを実行できる環境が必要です。

```powershell
.\build.ps1
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/bake.py
python tools/mpm/check.py
.\run_sand_vulkan.ps1 -Mpm
# DX12 の場合
.\run_sand_dx12.ps1 -Mpm
```

`bake.py` は 12 秒分の軌道を `build/studio.mpm`（約 74 MiB）に保存します。
粒の色や細かさ、着地や横滑りで舞う微粉の更新には、再ビルドだけで既存の軌道を使えます。
微粉は再生時に速度変化から生成する視覚効果です。砂の質量は減りません。
砂山の圧密・表層の滑り・静止時の揺れ対策を反映するには、上記の `bake.py` で軌道を再生成してください。
標準の乾砂を再生成した後は `python tools/mpm/check.py --settling` で表面と内部の流れ、底部の密度と最後の2秒間の動きを検査できます。
計算条件を変更したら再生成してください。アダプタ名が冒頭に表示されます。
ソフトウェアアダプタでも動作します。再生時の Python は不要です。

`-Studio` と同じカメラ、照明、注ぎ口の移動で比較できます。乱数と流量には差があります。
`C` で接写、`L` で光源切り替え、`Space` で停止、`.` でコマ送り、`R` で再生し直します。
MPM では `V` で奥行き表示（初期状態）と従来の平面表示を切り替えられます。
停止中も同じコマで比較できます。奥の粒ほど最大約58ミリ秒遅れて描かれ、手前の粒が奥の粒を隠します。
物理計算は2Dのままです。今回の表示更新は `.\build.ps1` で再ビルドすれば既存の軌道で使えます。
砂の厚みと光の方向に応じて、稜線を透ける光と粒の隙間に落ちる影が変わります。
`Space` で止めて `L` を押すと、砂の配置を保ったまま光を左右から当てられます。
描画データの形式が変わったため、以前の実行ファイルを使っている場合は `.\build.ps1` で再ビルドしてください。

着地時の減速と斜面の滑りから、読み込み時に砂煙と飛散粒子を生成します。
既存の `studio.mpm` はそのまま使えます。5 秒付近で接写にして、峰から跳ねる粒を観察できます。
MPM 版では事前計算した砂山を再生するため、マウス編集と連続投入は無効です。
通常の `-Studio` は従来どおりセルオートマトンで動作します。

### 砂丘に注ぐ

![砂丘の夕景](docs/sand/dusk.png)

C++ の変更を取り込んだ後は、一度ビルドし直してください。

```powershell
.\build.ps1
.\run_sand_vulkan.ps1 -Showcase
.\run_sand_dx12.ps1 -Showcase -CloseUp -FixedLight
```

- `-Showcase` で約5.8秒間砂を落とします。太陽は12秒かけて左から右へ移動し、夕方の位置で止まります。時間はシミュレーション上の値です（60ステップ/秒）。
- `-Showcase` に `-FixedLight` を足すと、接写動画と同じ光で落砂と着地を観察できます。
- `-Pour` なら固定光で砂を落とし続けます。指定なしなら手動です。どちらの起動スクリプトでも砂漠の接写用に `-CloseUp` を追加できます。
- `C` で全景と接写を切り替え、`P` で砂の供給を切り替えます。演出中に `P` を押すと、その時点の光で手動操作に移ります。
- `Space` で一時停止、停止中に `.` で1ステップ進みます。`R` で初期の地形と照明に戻り、起動時の演出を再開します。
- 左ドラッグで砂、右ドラッグで壁、`Shift`＋ドラッグで消去。`A/D` で太陽の左右、`W/S` で高度を調整します。

砂漠では、1280×720の2Dグリッドで粒を動かします。`src/sand_frame.cpp` が地形と粒のデータをまとめ、`shaders/splat.hlsl` が鉱物の色や稜線の影、`shaders/examples/03_sand.hlsl` が背景、粒の隙間、衝突で舞う砂煙を描きます。[接写と調整の手引き](REFERENCE.md)

### CPU テスト

Windows の描画環境を使わずに、砂粒のテクスチャ、落砂、砂煙、描画用データを検証できます。

```sh
cmake -S tests -B build/tests -DCMAKE_BUILD_TYPE=Release
cmake --build build/tests --config Release
ctest --test-dir build/tests -C Release --output-on-failure
```

## 本番 C++ プロジェクトへの移植

R&D で固まったシェーダーは、そのまま本番へ持っていけます（実験ハーネス依存は `common.hlsl` のみ）。

1. `main.hlsl`（+ 必要な `common.hlsl` の断片）を本番プロジェクトのシェーダーディレクトリにコピー
2. 本番側のビルドで `dxc` により DXIL / SPIR-V を生成（この環境の `compileShader` の引数がそのまま流用可能）
   - DX12: `dxc -T ps_6_0 -E PSMain -Fo out.dxil in.hlsl`
   - Vulkan: `dxc -spirv -T ps_6_0 -E PSMain -Fo out.spv in.hlsl`
3. C++ 側ユニフォームは `src/renderer.h` の `Uniforms`（float4 ×6 = 96B）と同一レイアウトで渡す

つまり「実験では PS だけ書き、本番ではその PS を自前の描画ループに差す」流れになります。

## 制限（実験用と割り切った点）

- 通常モードは画面全体を覆う三角形、砂モードでは粒の描画パスも使います。汎用の3Dメッシュ描画は未対応です
- 砂モードでは `splat.hlsl`、`common.hlsl`、`desert_light.hlsli` の変更も監視します。その他の依存ファイルを変更した場合はメインのシェーダーを保存し直してください
- Vulkan 側は最小構成（device 1台, swapchain, UBO 1個）。旧パイプラインは `vkDeviceWaitIdle` 後に破棄します

## トラブル

- `dxc.exe not found` → Vulkan SDK を入れるか `VULKAN_SDK` 環境変数を設定
- Vulkan init failed → `vulkaninfo` でloader/ドライバ確認。DX12版で動く構成か切り分け可能
- コンパイルエラー → `.shader_errors.txt` とウィンドウタイトルを見る

## 27　岩礁と砕波

プロジェクト直下の PowerShell で実行する。通常版は CPU で浅水流・泡・飛沫を計算し、30 fps のキャッシュを繰り返し表示する。岩の法線に応じた反跳、分裂前の水塊と分裂後の異なる大きさの滴を、露光中の4時点でマスクに投影する。DX12 と Vulkan で同じデータを使用する。

```powershell
./run_headland.ps1 -Mode dx12
./run_headland.ps1 -Mode vulkan -Frames 60
./run_headland.ps1 -Mode dx12 -Frames 12 -Capture
./run_headland.ps1 -Mode path -Frames 2 -Samples 2
```

- 通常版は build/headland/sea.bin を生成する。次回は build/Release/shaderlab.exe shaders/examples/27_headland.hlsl で直接再生できる。別のファイルには --headland-cache=build/headland/sea.bin の形式で空白を含まないパスを指定する。Capture は先頭の1枚を build/headland に保存する。
- path は CUDA と DXR 1.1 が必要。3D FLIP を計算し、非対称の気泡、露光中に動く水塊、屈折と水中の多重散乱を追う。通常版と流体の計算条件は異なる。HD の BMP 連番を build/dxr27/path_000000.bmp から出力する。再実行すると同名のキャッシュと画像を上書きする。画像は指定枚数分だけ使用する。

### 27 の軽量試写

`./run_headland.ps1 -Mode path -Fast -Frames 30` で1経路/画素、間接光フィルタ81点の試写を build/dxr27/preview_000000.bmp から出力する。再試写時は -Reuse を加えると同じフレーム数以内で流体計算を省ける。流体や飛沫の生成を変更したら再計算する。仕上げは -Fast を外す。表示されるGPU時間は経路追跡と空間フィルタのみ。

27 の岩は水膜の被覆率から光沢用法線と粗さを決める。通常版は直接光の GGX、path は可視微小面法線を使った経路追跡で描く。被覆率とフレネル近似の調整箇所は shaders/headland/wet_rock.hlsli。

### 27 の表面プローブ

`./run_headland.ps1 -Mode probe -Frames 30` で CUDA と DXR を使い、岩と海底の拡散戻り光を表面上の格子に記録する。-Fast で再評価を8方向から4方向に切り替える。-Reuse で前回の3D流体を再利用する。-Lighting は0が従来の影、1で環境遮蔽、2で接触影、3で有限光源の影、4で水膜の1回反射まで。probe モードでは全段階でプローブを使用する。出力は build/dxr27/probe_000000.bmp からの連番。

## 27番の光輸送とレンズ比較

-Transport で straight / single / legacy / multi / unlit / sparse / oneGI / oldPT / earlyGI / fullPT を比較できる。unlit が止めるのは集光だけ。oneGI は拡散・体積散乱後の継続を1回に制限し、鏡面と透過は別に扱う。次の点の局所照明は残り得る。

パストレーシングで -Camera thin または triplet を指定する。既定は ortho。薄レンズは約52 mm相当。triplet は空気間隔のある3枚6面を550 nmで逆追跡し、近軸近似で焦点を設定。絞りと露出を比較用に正規化した。実機校正、色収差、回折、ゴーストは未対応。開放付近で球面収差が目立つため、形状比較は F5.6、被写界深度の強調は薄レンズ F2 を使用。-Focus と -FocusEnd は m 単位で、逆距離で補間する。

例 `./run_headland.ps1 -Mode path -Reuse -Frames 2 -Samples 2 -Camera thin -Focus 1.85 -FocusEnd 3.1 -FStop 2`。

## 海面とカメラの8項目

headland_dxr の環境変数 HEADLAND_MARINE_MASK で有効にする処理の値を足す。未指定は255、0は全てオフ。PowerShellでは $env:HEADLAND_MARINE_MASK='251' で飛沫だけを外せる。試験後は Remove-Item Env:HEADLAND_MARINE_MASK で既定に戻す。ホストとシェーダーを一緒にビルドする。

|値|項目|適用先と近似|
|---|---|---|
|1|微細反射|DXR/PTに重力・表面張力を含む2方向の短波。画素幅による減衰は概算|
|2|微小気泡|水面から深くなるほど気泡の寄与を下げる。PTは区間始点で散乱係数を評価。DXRは水の色と減衰の近似|
|4|飛沫|大滴の上昇高さを手掛かりに未解像の微滴を推定。320×240の重みと高さの和を追加転送、約600 KiB/枚。可視面の手前最大1.8 mを6区間で積分。遮光や多重散乱は含まない|
|8|水中の前方散乱|PTのHG係数を澄んだ水0.68から気泡の多い水0.16へ補間。実測値ではない|
|16|動的集光|DXRの受光位置をセル中心基準で連続補間。旧9参照→16参照。PTへの重ね掛けなし|
|32|3枚レンズ|tripletの絞り位置に対する光線の傾き補正を1回追加。550 nmの近似|
|64|周辺減光|tripletの有効径による遮光にセンサー入射角のcos⁴を追加。従来の画面座標減光は併用しない。瞳倍率の厳密な校正は未実施|
|128|海面付近の霞|平均海面上で高さに対し指数減衰する密度をカメラから可視面まで積分。高さ尺度2.8 mは局地的な演出で気象境界層の予測ではない|

## 岩礁の形状・材質・濡れ

地形生成の周期的な切れ目を、長さと深さの異なる節理、斜めにずれた岩盤、角の欠けと低い転石に変更。liquid/headland.cpp の rock と shaders/examples/27_headland.hlsl の faultDistance は同じ座標で割れ目を決める。旧キャッシュで新しい材質だけを見る場合は溝が合わない。新しい地形には sea、volume、wall を同じ実行で再生成する。HEADLAND_FLIP_PAUSE_MS は計算ステップごとの休止ミリ秒。未設定は0。

岩の格子は高低差の小さい対角線で分割。地形は単一高さなので張り出しや貫通洞窟は作れない。PTは反射の向きに連続的な水膜法線、光線の始点と裏面検査に三角形の法線を使う。石の細い亀裂は近い二点の距離差の勾配で両側を傾けた。大きな節理以外は材質の凹凸で流路を変えない。高さ、保水履歴、窪みで濡れを変え、接写では細かい粒を足す。間接太陽光の分離を岩にも適用。

## 水中吸収の6波長試験

PTで環境変数 HEADLAND_WATER を選択。未設定または rgb は従来の固定RGB。mean は同じ6係数を2個ずつ算術平均、six は波長別に指数減衰、meanCoastal と coastal はそれぞれに動的な懸濁物を追加する。例は PowerShell で $env:HEADLAND_WATER='coastal'。戻す場合は Remove-Item Env:HEADLAND_WATER。DXRのハイブリッド描画には適用しない。

440、480、520、560、610、660 nmの純水吸収に沿岸の色調用の項を足した。各色2波長を等量で初期化し、水中区間をまたいで残存比を保持。浮遊物の濃度は流速、衝突、巻き込み空気、水深、底からの高さから区間始点で推定する。濃度の移流・沈降や塩分、プランクトンの個別計算は未対応。光源、材質、屈折率、散乱方向、カメラを分光化していない。

## 岩への斜めの入射と打ち上げ

HEADLAND_DEFLECT は壁際のFLIP粒子を細かい地形の法線に沿って横と斜面上方へ振り分け、圧力投影に渡す。HEADLAND_CROSSING は造波部で方向の異なる3成分を水平速度の両軸に与える。HEADLAND_FAN は水面の鉛直速度を砕波と飛沫に反映。水の塊を横に分ける際、質量比0.21、0.58、0.21とし、横へ広げる分だけ鉛直速度を削る。いずれも既定オンで環境変数の値0で無効。キャッシュは再生成する。HEADLAND_ELEVATION はレンズ使用時のみ俯角20〜85度。未指定は従来の視線。

## 引き波と白波の厚み

-Backwash で圧力変動を起点にした短い波と岩上の排水、-FoamRelief で白波の形状を有効にする。既定は従来版。対応する sea.bin と wall.bin を tools/headland_ebb.py に渡して補助場を作る。既存の反射を含むFLIP結果へ一方向に追加する描画用の近似で、FLIPに反射エネルギーや液量を戻さない。古い補助場は再生成する。

HEADLAND_EBB が補助ファイル。HEADLAND_EBB_MODE の各ビットは1が補助波、2がPTの薄膜、4がPTの高速な泡と微細法線の露光、8が泡の厚みと水面の緩和。補助場の4成分は変位、流れる膜の量、泡の厚さ、近傍の平均厚さ。毎秒60ステップ、伝播速度上限2.1 m/s、変位上限5.5 cm。水位低下時の一時貯留と斜面への排水は表示専用で、岩の薄膜は材質表現。

泡の密度と空気量、衝突、流れに合わせた模様から水面を持ち上げる。中点の高さと両端の線形補間の差が3.5 mm以上の辺を分割し、同じ辺では両側で同じ判定を行う。水面を構成する辺でのみ2回緩和する。泡単体の三次元流体ではない。

## 岩棚の薄膜、落水、白波の間を進む短波

パストレーシング用の追加オプション。既定はすべてオフ。新規 FLIP の -TideLayers は 0〜2、既定 1。2 では初期粒子を水平方向の各列で一層（17 cm）増やす。再利用時はキャッシュの初期水位を引き継ぐ。

- -RockWater は岩際の密度だけを平滑化し、浅い水と排水履歴から岩と同じ対角線の三角形で膜を張る。膜厚を補間して薄い縁の泡を減らす。段差からは放物線に沿う細い帯を張る。屈折先の岩色と吸収は局所近似。帯は背景を透過する開いた面で、流体への質量の戻しや着水の再衝突は扱わない。
- -Chop は反射波と泡の厚みを有効にし、流れの発散・渦度・泡量・速さに応じて6方向の短波（波長0.43〜1.28 m）を合成する。交互にリセットする移流座標と固有位相で山が泡の間を通過する。戻り波と同じ高さ成分に格納する。浅瀬での分散関係は深水近似。泡の閉じた網目を部分的に切り、浅瀬の微細法線を複数方向に分散する。岩の排水も使う場合は -Backwash を併用する。
- 既存の補助ファイルには短波が入っていない。直接実行時は headland_ebb.py に --chop を渡し、HEADLAND_EBB_MODE に 32、8、1 を含める。全機能は 63。

### 岩の光沢と高密度の水膜

-RockWater の濡れた岩は、濡れ色の変化と鏡面反射の被覆率を分ける。濡れ履歴、流下量、鉱物粒と割れ目で粗さと反射方向を変える。岩の上部に残った飛沫は高さに基づく演出。反射の強さも画作りのために調整している。

-FineFilm は -RockWater を含む。岩を構成する元の三角形ごとに水膜を縦横4分割し、水平間隔を 8.5 cm から 2.125 cm にする。厚さは3次Bスプラインと動く細かな起伏から生成し、急斜面では水膜が主流体と重なる範囲を広げる。岩から離れた主流体の小片を減らす処理は岩棚の上に限定。落ち際は足元の泡量でなじませる。FLIP の 17 cm 格子や岩の形状自体は同じ。落水帯の断面、岩の下端と波の接点にはまだ角張りが出る。

直接指定は従来の 63 に 64 を加えた 127。HEADLAND_DXR_PAUSE_MS を 0〜60000 にすると、DXR の完了フレーム間に指定ミリ秒の休止を入れる。既定は 0。ピーク負荷を制限する機能ではない。

## 岩棚の材質と流下する水膜

パストレーシングで -CliffPBR と -LocalFlip を併用する。前者は -FineFilm と -Backwash、後者は -Chop を含む。既存の局所キャッシュを使う場合は volume.bin.local も必要。CLI では HEADLAND_CLIFF=1 で材質だけ、2 で変位と飛沫を含め、HEADLAND_RUNOFF で headland_runoff が書く膜厚ファイルを指定する。隣の同名 .flux ファイルが放出履歴。-LocalFlip に相当する環境変数は HEADLAND_LOCAL_FLIP=1。

- 岩は assets/headland の CC0 素材を三平面投影し、法線、粗さ、色、遮蔽と高さを併用する。AO と凹部の高さから亀裂の暗さを近似。濡れ色と鏡面反射の法線は分けている。
- 160×120セルの岩棚は一辺を4分割し、2.125 cm 間隔に変位させる。外周には隣接面との接続用の三角形を張る。静止岩とその高さを再利用。主流体の局所圧力計算・衝突は8.5 cmのまま。細かい高さは付着膜の移動に反映する。
- 付着膜は180 Hzで、地形に沿う流束で更新する。局所格子の密度で補給を制限し、斜面を出る流束を最大16時点参照。深さだけで放出すると空中に塊が残る。密度の合流は主流体がある場所に寄せ、細い落水は帯で表す。主流体へ質量は戻していない。膜厚の保存値は約131 mmで飽和する。
- 高速の飛沫は1.65〜3.85 m/sを遷移帯とし、近傍の飛沫密度も使って白い拡散成分と透明な水滴を混ぜる。速度だけで決まる物理則ではない。

## 岩際の細密衝突と濡れた光沢の安定化

`-FineContact` で LocalFlip と CliffPBR も有効にし、主流体の粒子が岩に当たる面を 2.125 cm 間隔（641×481 頂点）にする。再計算には新しい出力先を使う。既存キャッシュの衝突結果は変わらない。圧力は岩際 8.5 cm、外側 17 cm。高さ場なので庇の裏や微小な水路の圧力は解けない。

描画と同じ岩の変位と対角線を使い、粒子を細かく進めて接触区間を5回二分し、接線速度を残す。下端では主流体の密度を隣接する岩内部へ局所的に延長して等値面の巻き込みを抑える。これは面抽出用の補正。濡れた岩の筋の周期移動を外し、動く水膜の乱れは流出と速度に応じて変える。画素内・開口・静止岩の反射の乱数を時間方向に揃えた。細かい粒状感が固定される場合がある。

## 岩の溝・引き波の側面・衝突で舞う微滴

-FineContact で再計算する。局所格子の過密補正の平衡粒子数を8から1に修正。壁付近をセルに登録し、8.5 cm 未満の近接対が接近する場合や詰まる場合に反発を加える。中点が岩内の対は除外。粒子別の上限があるため厳密な運動量保存は保証しない。露出した斜面では重力予測と投影後の速度差のうち接線成分を一部戻す。面抽出は側方の水のつながりを評価し、岩の薄膜を横方向にも最大9 mm未満張り出させる。

volume.bin.impact に各列の入射法線速度二乗のピークを保存（戻り飛沫はサイズで重み付け）。30 Hzで18フレーム分の履歴から微滴の上昇・移流・拡散を近似し、パストレーシングでカメラから最初の面まで最大2.7 mを9点積分する。蒸発や気体流の計算はしない。高さの異なる雲を一列にまとめる限界がある。従来のキャッシュには追加霧がない。同じ計算の volume.bin と .impact を組にし、追加霧だけ止める場合は環境変数 HEADLAND_NO_PLUME を1に設定、復帰時は削除する。

## 岩の溝の薄膜輸送と岩肌の法線

2.125 cm の薄膜格子で、主流体の横速度を補給時に混合する。乾いた面の残留速度を消し、段差を越えられる上流側の深さだけを移す。膜から主流体への質量・運動量の返却は未実装。面ごとの移送と、映像用の補給・減衰・流出履歴を区別する。既存の主流体キャッシュは再利用できるが、薄膜は headland_runoff で新規出力する。

描画側では変位後の地形と水深から水面勾配を再構成し、周期的な隆起を従来の24%に抑えた。岩は変位メッシュの法線を反映し、鉱物色と窪みの陰影を調整。濡れの光沢と下地を別々に扱う。

## 岩上の水膜、波先の塊、流れ同士の小さな跳ね

- 主流体から薄膜への補給を接触で制限。移流前後に水深と泡の量（水深×濃度）を集計し、同じ上流側の水で泡を運ぶ。水面に付けていた周期的な形状変位を新キャッシュでは止め、薄膜の厚さに近い形状を描く。反射・白さには補助的な模様が残る。
- 波先の寿命付き粒子も近距離の相互作用に参加させ、半径の3乗で質量を近似して速度変化を配分。飛ぶ方向に沿う変形をDXRの交差判定・法線・境界箱に反映。親から子への分裂と空中の抗力は近似。
- 小さな跳ねは岩への衝突判定から独立。薄膜の最後のサブステップで向かい合う二面から両方とも水が来た場合に限定する。水深3 mm以上、地形高8 cm以上、周囲の連発を6フレーム抑制。半径3.5〜6.5 mm、重力による自由飛行。膜に質量を出し入れしない描画演出。主流体との結合は依然一方向。
- 新規生成した薄膜ファイルは .flux、.foam（下位8ビットに泡、上位8ビットに131.07 mm超の厚さを0.5 mm単位で追加）、.spritz を組にする。HEADLAND_NO_SPRITZ=1 で小さな跳ねだけ外せる。既存キャッシュには新しい情報はない。

## 縁を離れた流れの履歴と滴への移行

新しい薄膜キャッシュ（.foam と .flux あり）を使う局所DXR描画で、現在の水膜の有無から落下中の帯を切り離した。16フレームの流出履歴を使い、離れた時刻の流量と重力加速から断面幅を推定。弱い流れでは幅8.5 cm分を積算し、5〜9 mL相当の描画用の塊ができる時刻を区間内で補間する。近隣の最大流量と地形・水面で表示を制限する。途中開始では蓄積量を先頭から復元する。滴の大きさ、流れの切替、くびれは近似。接触角や表面張力の直接計算、主流体への返却は行っていない。

## 岩の付着と引き波の白い筋

2.125 cm格子の薄膜の自由表面で、隣との高さの差を斜辺で正規化し、曲率による圧力を水頭差に追加。乾いた隣は曲率計算から除外。薄く遅い流れに限り乾いた岩へ広がる抵抗を加え、濡れの履歴で弱める。滴の離脱前に蓄積体積に応じた球状の膨らみを描く。接触角の計測や毛管長以下の形状の直接解法ではない。主流体への双方向結合は未実装。

局所FLIPのDXR描画では、急な圧縮が止まっても輸送済みの泡量、移動する筋、水深から古い泡の被覆を補う。画面の残像は使わない。

### 岩棚の落水と白波

FineContact と局所 FLIP、体積出力を併用すると、対向流の持ち上げ、泡の合流輸送、水膜から主流体への粒子の復帰が有効になる。HEADLAND_EXCHANGE は 0〜3 の段階切替で既定は 3。離脱のみ止める対照は HEADLAND_PASSIVE=1、戻すときは変数を削除する。条件ごとに別の出力先を使う。.ledger は粒子収支、.shore は混合長近似の乱れと空気・気泡・浮砂・底面抵抗・着水強度。落水の描画は流量履歴による近似。

### 岩棚に残る水の検証

FineContact で岩のくぼみへ保留した水と泡を、露出後に流動層へ返す。新しい volume.bin.flight は飛行中の粒子の位置と速度を含み、対応する体積キャッシュと組み合わせて使用する。速度方向の液面再構成と薄膜の破断を併用し、静かな場所では古い泡の被覆を減らす。旧キャッシュの比較には別の出力先を使う。

### 縁の流出と破断

岩の縁で流量を即時成分と二段の遅延成分へ分けて離脱に使う。詳細描画では落下速度に合わせてくびれを切り、飛行粒子の格子内位置による密度の揺れを補正する。headland_runoff.exe sea.bin --live-feed 新規出力 156 volume.bin.local で同じ主波を入力した補助膜の再計算が可能。既存キャッシュを再利用すると流出時刻は変わらない。

### 岩の上下に流れを作る実験

局所 FLIP と細密衝突を使う場合、HEADLAND_3D を 1〜5 にすると、順に三次元の岩の衝突場、局所 APIC 混合、粒子再配置、気泡移流、液体架橋を追加する。未指定と 0 は従来の高さ場。岩の空洞は物理計算側で生成しており、描画用の岩はまだ高さ場。体積出力と HEADLAND_VELOCITY を設定しログを sim.txt に保存すれば、段階 5 を tools/headland_volume.py で検査できる。

### 岩と液面の共通座標

新しい詳細岩モードは volume.bin.sdf があれば衝突格子から天井を含む岩メッシュを抽出する。HEADLAND_3D=6 は等質量の二分割と近傍統合、7 は 4.25 cm の粒子密度からの液面抽出を追加。段階 7 の追加 .surface は 1 枚 6,640,704 バイト。飛行粒子の .weights を含めて同じ走行のキャッシュを使う。診断は tools/headland_volume.py で実行できる。
