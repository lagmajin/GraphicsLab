# 参考ライブラリ候補（レンダリング）

ShaderLab の 4 本柱（シェーディング / ボリューム / レイトレーシング / 物理カメラ）と
汎用レンダラの段階に合わせて、参照・流用候補を整理する。ライセンスは 2026-12 時点で
各リポジトリの LICENSE を確認したもの。使う場合は出典とライセンス文を同梱する。

## 優先度 A: すぐ参照・採用できる

| ライブラリ | ライセンス | 言語/形式 | 何に使うか |
|---|---|---|---|
| [cgltf](https://github.com/jkuhlmann/cgltf) | MIT | 単一ヘッダ C | 汎用レンダラ段階4の glTF 2.0 ローダ。メッシュ/UV/マテリアル/カメラ/ライトの取り込み。ShaderLab の C++ ハーネスへ追加しやすい。プロトタイプは `tools/gltf_mesh.ps1` のサブセットで先行実装済み（`.gltf` + 三角形/ノード変換） |
| [meshoptimizer](https://github.com/zeux/meshoptimizer) | MIT | C++ | メッシュ最適化・簡略化・圧縮。BVH/インスタンス化の前処理 |
| [pbrt-v4](https://github.com/mmp/pbrt-v4) | Apache-2.0 | C++20 | BSDF/ボリューム/MIS/分光/薄レンズカメラの**参照実装兼オラクル**。30/31 の収束・エネルギー検証の比較対象 |
| [Mitsuba 3](https://github.com/mitsuba-renderer/mitsuba3) | BSD-3-Clause（独自の enhancement 条項付き、下記） | C++/Python | ボリューム輸送・ヌル衝突・分光・随伴法の参照。高さフォグ/多重散乱の検証に使える |
| [MoonRay](https://github.com/OpenMoonRay/openmoonray) | Apache-2.0 | C++/Python | DreamWorks の本番向けレンダラ。ライト/ボリューム/BSDF の構成と産業用途の設計を読む教材。商用コードベースなのでエンジン取り込みはせず設計参照に留める |
| [LuxCoreRender / LuxCore](https://github.com/LuxCoreRender/LuxCore) | Apache-2.0（COPYING.txt、下記） | C++ | コースティクス/双方向パス/MLT など光輸送の設計参照。組み込み API の境界とサンプリング戦略を読む |
| [Bruneton Atmospheric Scattering](https://github.com/ebruneton/precomputed_atmospheric_scattering) | BSD-3-Clause | C++/HLSL/GLSL | 大気の多重散乱・空の色・空気遠近法・遠景の霞の事前計算リファレンス。30/31 の大気検証オラクルに |
| [Hillaire / UnrealEngineSkyAtmosphere](https://github.com/sebh/UnrealEngineSkyAtmosphere) | MIT (Epic Games) | HLSL | リアルタイム向けスカイアトモスフィア（透過 LUT・多重散乱・空気遠近法）。31 の空/フォグの HLSL 参照。論文/ブログの図表は MIT 対象外なので出典明記 |
| [tinybvh](https://github.com/jbikker/tinybvh) | MIT | 単一ヘッダ C++ | CPU/GPU 両対応の BVH 構築・走査。プロトタイプは `gen_scene.ps1` の median-split BVH + `31` の反復走査で先行実装済み。大規模メッシュを GPU バッファ化する段で参照 |
| [Embree](https://github.com/RenderKit/embree) | Apache-2.0 | C++ (CPU) | CPU 側 BVH の性能基準。GPU が主なら tinybvh/DXR を優先 |
| [AMD FidelityFX Denoiser](https://github.com/GPUOpen-Effects/FidelityFX-Denoiser) | MIT | HLSL | リアルタイムデノイザ。HLSL かつ DX12/Vulkan 向きで、このリポジトリの制約に最も合う |
| [AMD FidelityFX SPD](https://github.com/GPUOpen-Effects/FidelityFX-SPD) | MIT | HLSL | 単一パス・ダウンサンプラ。ブルーム/トーンマップ前処理の置き換え候補 |
| [OpenEXR](https://github.com/AcademySoftwareFoundation/openexr) | BSD-3-Clause | C++ | HDR/線形画像の入出力。ヘッドレス出力の EXR 化 |
| [OpenColorIO](https://github.com/AcademySoftwareFoundation/OpenColorIO) | BSD-3-Clause | C++ | 色管理設定（ACES/AgX 等）の参照。CPU 側の色変換/検証に使う |

## 優先度 B: 段階3〜5で効く

| ライブラリ | ライセンス | 言語/形式 | 何に使うか |
|---|---|---|---|
| [NVIDIA Falcor](https://github.com/NVIDIAGameWorks/Falcor) | BSD-3-Clause | C++/HLSL/DXR | DXR パストレース、ReSTIR、デノイズ、リアルタイム GI の構成参照。27 の DXR 骨子と比較する教材になる |
| [NVIDIA NRD](https://github.com/NVIDIAGameWorks/RayTracingDenoiser) | NVIDIA RTX SDK License（OSI ではない） | HLSL | リアルタイムデノイザの HLSL 実装。ライセンス条件を確認してから参照/採用する。再配布制限に注意 |
| [Intel Open Image Denoise](https://github.com/RenderKit/oidn) | Apache-2.0 | C++/CPU/GPU | オフライン静止画のデノイズ。31 のヘッドレス出力を外部ツールとして後処理する候補 |
| [OpenVDB](https://github.com/AcademySoftwareFoundation/openvdb) / NanoVDB | Apache-2.0 | C++ | 3D ボリューム/VDB の取り込み。NanoVDB は GPU 向けの密でない表現 |
| [Slang](https://github.com/shader-slang/slang) | Apache-2.0 WITH LLVM-exception | シェーダー言語/コンパイラ | MaterialX ノードグラフから HLSL を生成する将来案。DXC の HLSL パイプラインを維持するなら次段 |
| [Diligent Engine](https://github.com/DiligentGraphics/DiligentEngine) | Apache-2.0 | C++ | D3D12/Vulkan 抽象化の参照。既存ハーネスを置き換えるほどではないが、リソース管理/フレームインフライトの比較に |
| [bgfx](https://github.com/bkaradzic/bgfx) | BSD-2-Clause | C++ | クロス API 抽象化の比較用。ShaderLab は DXC/HLSL 直結なので採用優先度は低い |
| [colour-science](https://github.com/colour-science/colour) | BSD-3-Clause | Python | 分光/色順応/トーンマップの数値検証。レンダラ本体ではなくテスト用オラクル |

## 優先度 C: 状況に応じて

- **glTF サンプルアセット**（Khronos の glTF-Sample-Assets）: 材質/カメラ/ライトの
  回帰シーン。アセットごとにライセンスが異なるため個別確認。
- **stb_image / stb_image_write**（public domain / MIT）: PNG/JPEG/EXR の簡易読み書き。
- **Cycles / Blender**（Apache-2.0 / GPL）: 本番パストレースの設計比較。GPL のため
  コード流用ではなく出力比較に留める。
- **RTXDI / RTXGI**（NVIDIA RTX SDK License）: ReSTIR/DDGI の参照。NRD と同様に
  ライセンス確認が前提。

## 採用しない/急がない判断

- Filament、Diligent、bgfx、Falcor を**エンジンごと**取り込むと、現在の
  「HLSL のみ・DXC で DXIL/SPIR-V・最小 Win32 ハーネス・DX12/Vulkan パリティ」の
  制約と重複する。仕様・アルゴリズム・シェーダー断片を借りる。
- MaterialX の標準生成器は HLSL 非対応なので、GLSL へ寄せるよりは自前の
  定数評価/HLSL 生成サブセットを育てる。
- パストレースの積分・多重散乱ボリューム・薄レンズカメラは Filament ではなく
  pbrt-v4 / Mitsuba 3 / 既存 27/30/31 を参照する。

## ライセンス運用

- **出力比較・検証オラクル**（pbrt-v4、Mitsuba 3、MoonRay、LuxCore を別プロセス/別ツール
  として動かして画像・数値を比べる）は、コードを混ぜない限り最も安全。再配布するなら
  実行バイナリやデータのライセンスも個別確認。
- **コードを流用する場合**は MIT/BSD は著作権表示とライセンス文を保持、Apache-2.0 は
  LICENSE と NOTICE、変更ファイルへの告知を同梱（`THIRD_PARTY_NOTICES` など）。
  出典 URL とコミット/バージョンをコメントに残す。
- **Mitsuba 3** の `LICENSE` は BSD-3-Clause の本文＋任意の Enhancement 条項
  （改良を公開した場合の非独占ライセンス付与）で、SPDX 上は BSD-3-Clause 扱いでよいが
  原文をそのまま同梱する。プラグイン/依存ライブラリごとに別ライセンスがある点に注意。
- **LuxCore** は現行 `COPYING.txt` が Apache-2.0（旧版は GPL 系の時期がある）。
  採用時は固定したバージョンの `COPYING.txt` を確認し、同梱の OIDN/OpenCL/Boost 等
  依存のライセンスも確認する。
- **Bruneton** は BSD-3-Clause。作者名・貢献者名を推奨目的で使わない条項
  （no-endorsement）と、事前計算テクスチャを配布する場合の出典表示に注意。
- **Hillaire / UnrealEngineSkyAtmosphere** は MIT だが、ブログ記事や論文の図・コード
  断片そのものは別扱い。UE プラグインのコードから HLSL 関数を移植する際は MIT 表示を残す。
- GPL 系（Cycles/GPL など）と NVIDIA RTX SDK（NRD/RTXGI/RTXDI）はコピーレフト/
  専用条項があるため、コードを流用せず出力比較と設計参照に留める。
- アルゴリズム・数式・アイデア自体は著作権の対象外だが、コードの表現・コメント・
  ルックアップテーブルをそのまま写さない。写す場合は上記の帰属を必ず付ける。

## 次の一手（候補）

1. `cgltf` で glTF シーンを取り込み、`scenes/` の sphere/box/plane を
   メッシュ/UV/テクスチャへ拡張する。
2. 31 のヘッドレス出力に OpenEXR 保存を足し、OIDN か自前デノイザで比較する。
3. 三角形/BVH は StructuredBuffer（`scene_generated.bin`、t5/t6）化済み。次に tinybvh 由来の SAH/HLBVH 構築と大規模メッシュのメモリ/走査性能を扱う。
4. FidelityFX Denoiser を HLSL のまま 31 の低 spp 出力へ適用し、
   DX12/Vulkan パリティを確認する。
