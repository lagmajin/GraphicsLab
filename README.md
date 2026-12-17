# ShaderLab — DX12 / Vulkan シェーディング実験環境

[2D と薄層 3D の砂柱を比較する](tools/mpm/README.md#薄層-3d-の砂柱実験)　[比較動画](https://shaderlab-sand-films.perfectmap4.chatgpt.site/#slab)

**[2D MLS-MPM 砂の実験室](#砂の実験室2d-mls-mpm)**　[比較実験の手順](tools/mpm/README.md)　[実験済みの HTML・CSV をダウンロード](docs/sand/friction-study.zip)

C++ を毎回書かなくていいように、裏側に小さなハーネス（Win32 + DX12 + Vulkan）を1回だけビルドし、
表向きは **HLSL ファイルを編集→保存で即ホットリロード** だけする実験環境。

同じ `VSMain` / `PSMain` の HLSL を `dxc` で
- DX12: DXIL にコンパイル
- Vulkan: SPIR-V にコンパイル (`-spirv`)

して両方で実行します。GLSL は書きません。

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

### 砂の実験室（2D MLS-MPM）

![同じ砂柱の崩落開始から約1.3秒後。左は乾砂、右は湿砂](docs/sand/mpm-columns.png)

左が乾砂、右が湿砂です。どちらも同じ位置に置いた 8,192 個の物質点を重力で崩しています。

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

値はグリッドとフレームを基準にした実験用です。湿砂は粘着力、反射、色、砂塵量の変化で近似します。
水の浸透や排水、個々の粒の形状は計算しません。角ばった砂は摩擦を強めています。
MPM では圧力と層同士のずれ方に応じて内部摩擦を変える μ(I) 則を使います。
表の内部摩擦は基準値です。[論文と実装の違い](REFERENCE.md#rate-dependent-granular-friction)も参照してください。
静止時の微動を抑える処理も含め、既存のシーンに反映するには同じ条件で `bake.py` を再実行してください。

再生中は左右キーで一時停止して 1 コマずつ前後に移動できます。`Shift` 併用で 30 コマ、
`Home` と `End` で最初と最後に移動します。`1`、`2`、`3` で 0.25 倍、0.5 倍、等速に切り替えます。

#### コマンドで条件を指定する

```powershell
python tools/mpm/bake.py --scene column --material damp
python tools/mpm/bake.py --scene dome --material angular --radius 24 --gravity 0.015 --name arch
python tools/mpm/check.py column-damp arch
.\run_sand_vulkan.ps1 -Clip column-damp
.\run_sand_dx12.ps1 -Clip arch
```

`--friction`、`--cohesion`、`--floor` で砂質の初期値を個別に変更できます。
`--radius` は半円のシーン専用です。範囲は `python tools/mpm/bake.py --help` で確認できます。
保存先は `build/<保存名>.mpm` です。同名で再計算すると置き換わります。
落下中の粒の偏りを減らした放出方法を使うには、軌道を再計算してください。
引数なしの計算は従来の `studio.mpm` を更新します。以前の MPM1 形式も読み込めます。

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
停止中も同じコマで比較できます。手前の粒が奥の粒を隠します。奥行きによらず現在のコマの位置と速度を使い、接地時刻と影をそろえます。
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
