# ShaderLab — DX12 / Vulkan シェーディング実験環境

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
  float4 iTime;       // x = 秒
  float4 iResolution; // xy = 画面px
  float4 iMouse;      // xy = 0..1
  float4 iTweakA;     // ドラッグ量
  float4 iTweakB;     // WASD/QE, w=ポーズ中1
};
```

`screenUV(pos)` でアスペクト補正済みUVが得られます。`VSMain` は common.hlsl に入っているので
書くのは `PSMain` だけでOKです（自前VSが必要なら上書き可）。

## 例

- `shaders/examples/01_waves.hlsl` — 波＋リング
- `shaders/examples/02_raymarch.hlsl` — SDFレイマーチ (torus+sphere), ドラッグで回転

## 砂シミュ着色モード (`--sand`)

CPU側の最小砂シミュ（`src/sand.cpp`: 砂/水/壁、1280x720）がグリッドをGPUに渡し、
砂粒の着色は `shaders/splat.hlsl`、背景と粒の隙間は `shaders/examples/03_sand.hlsl` で調整できます。

```powershell
.\run_sand_dx12.ps1
.\run_sand_vulkan.ps1
```

どちらも `-Pour` を付けると、稜線の左に細い砂の流れを落とし続けます。例は `.\run_sand_vulkan.ps1 -Pour` です。C++ の更新後は先に `.\build.ps1` を実行してください。

- 左ドラッグ: 砂を出す / 右ドラッグ: 壁 / `Shift`+ドラッグ: 消去 / `R`: 初期シーンに戻す
- 砂漠では `A/D` で太陽を左右に移動、`W/S` で高度を調整。初期状態から `S` を約0.7秒押すと夕方の色合いになります。
- 着色: 高さ場の法線、谷のAO、表面からの埋没で暗く、水際のwet、左上からの高さ場シャドウ、
  粒ごとの色ムラ(SEED)、ピクセルの微細ノイズ、キラつきグリント
- グリッド＋列ごとの表面高さを `StructuredBuffer<uint> SandGrid : register(t1)` で受けます
  （本番シミュがある場合は自前の密度/マテリアルテクスチャに差し替え、着色部だけ移植）

## 本番 C++ プロジェクトへの移植

R&D で固まったシェーダーは、そのまま本番へ持っていけます（実験ハーネス依存は `common.hlsl` のみ）。

1. `main.hlsl`（+ 必要な `common.hlsl` の断片）を本番プロジェクトのシェーダーディレクトリにコピー
2. 本番側のビルドで `dxc` により DXIL / SPIR-V を生成（この環境の `compileShader` の引数がそのまま流用可能）
   - DX12: `dxc -T ps_6_0 -E PSMain -Fo out.dxil in.hlsl`
   - Vulkan: `dxc -spirv -T ps_6_0 -E PSMain -Fo out.spv in.hlsl`
3. C++ 側ユニフォームは `src/renderer.h` の `Uniforms`（float4 ×5 = 80B）と同一レイアウトで渡す

つまり「実験では PS だけ書き、本番ではその PS を自前の描画ループに差す」流れになります。

## 制限（実験用と割り切った点）

- フルスクリーン固定。3Dメッシュ/テクスチャ/複数パイプラインは未対応（必要になったら拡張）
- `#include` した他ファイルの変更は自動検知しません（main.hlsl を保存し直せば再コンパイルされます）
- Vulkan 側は最小構成（device 1台, swapchain, UBO 1個）。旧パイプラインは `vkDeviceWaitIdle` 後に破棄します

## トラブル

- `dxc.exe not found` → Vulkan SDK を入れるか `VULKAN_SDK` 環境変数を設定
- Vulkan init failed → `vulkaninfo` でloader/ドライバ確認。DX12版で動く構成か切り分け可能
- コンパイルエラー → `.shader_errors.txt` とウィンドウタイトルを見る
