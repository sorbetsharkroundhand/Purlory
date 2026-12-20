/// Candidate pins only; release lineup/license approval remains with #180.
/// Captured from immutable Hub model-info inventories on 2026-10-02.
public enum PinnedModelCatalog {
    public static func manifest(for id: String) -> ModelInstallManifest? {
        all.first { $0.id == id }
    }

    public static let all: [ModelInstallManifest] = [
        .init(id: "prism-ml/Ternary-Bonsai-27B-mlx-2bit", revision: "70f75f3ad081ab840a42f3304c02c27e7f89bfb7", files: [
            .init(
                path: "chat_template.jinja",
                size: 7764,
                digest: "a8755d827c0a7b614c246c4060dfd58ab352a8ff",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "config.json",
                size: 3790,
                digest: "f0edd7f6e96ceab5b9640e4c70896a4d0273adb5",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "model.safetensors",
                size: 8_490_785_104,
                digest: "8acd4597893ea7004e2d7336c3cf6e3157b8896592bbcf066db004021e45846b",
                algorithm: .sha256
            ),
            .init(
                path: "model.safetensors.index.json",
                size: 185_580,
                digest: "9703ae160d35603eb73fb46864c305f326be5914",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "preprocessor_config.json",
                size: 390,
                digest: "2ea84a437d448ff71b08df68fdd949d5cc4ebb64",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "processor_config.json",
                size: 44,
                digest: "3278521d24807e2c82cb7bf91b14792f0728762b",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer.json",
                size: 19_989_343,
                digest: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4",
                algorithm: .sha256
            ),
            .init(
                path: "tokenizer_config.json",
                size: 1098,
                digest: "e15d4cc343e26fd4b2fdc18ffecfc256b90a547b",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "video_preprocessor_config.json",
                size: 385,
                digest: "3ba673a5ad7d4d13f54155ecd38b2a94a6dac8fe",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "vocab.json",
                size: 6_722_759,
                digest: "0aa0ce0658d60ac4a5d609f4eadb0e8e43514176",
                algorithm: .gitBlobSHA1
            )
        ]),
        .init(id: "mlx-community/GLM-4.7-Flash-4bit", revision: "1454cffb1a21737e162f508e5bc70be9def89276", files: [
            .init(
                path: "chat_template.jinja",
                size: 3120,
                digest: "2ab98ef068d62829d17c5ade1827b9f013fa2bbf",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "config.json",
                size: 1368,
                digest: "973a899ea1971d85f41a08f99acddf4c50559ce1",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "generation_config.json",
                size: 181,
                digest: "1dfa4cbf88115f19b4c6fcb086cc5669d2ce5e57",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "model-00001-of-00004.safetensors",
                size: 5_357_453_035,
                digest: "540741ab088c32f7338636c82c601399c0db6c11c965ac2c2865e9400d32dd8b",
                algorithm: .sha256
            ),
            .init(
                path: "model-00002-of-00004.safetensors",
                size: 5_363_462_379,
                digest: "28749aa10a019ffa2a68e12a94c3883e5102942b310937667bb359221a4d4a8d",
                algorithm: .sha256
            ),
            .init(
                path: "model-00003-of-00004.safetensors",
                size: 5_363_462_333,
                digest: "5c6896cb4c209344aac52eb9784d34145bf752aa99653d480d211f8261d5449b",
                algorithm: .sha256
            ),
            .init(
                path: "model-00004-of-00004.safetensors",
                size: 768_064_072,
                digest: "48361cae86bb6d78ac246a1a23ec92e863eef276e9bc285ec6a7cbb5f8bc0f07",
                algorithm: .sha256
            ),
            .init(
                path: "model.safetensors.index.json",
                size: 182_847,
                digest: "f62dfb56c72c1c1c00b5daf41d86d441360ecf59",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer.json",
                size: 20_217_424,
                digest: "ad47af68eb0dfcc868258957578831a793a15858b88e2f8325d644fc77f4fb1c",
                algorithm: .sha256
            ),
            .init(
                path: "tokenizer_config.json",
                size: 1213,
                digest: "a58a01fddd9816a6ebad5e4589f18461fa00ff30",
                algorithm: .gitBlobSHA1
            )
        ]),
        .init(id: "mlx-community/Qwen3.6-35B-A3B-4bit", revision: "38740b847e4cb78f352aba30aa41c76e08e6eb46", files: [
            .init(
                path: "chat_template.jinja",
                size: 7764,
                digest: "a8755d827c0a7b614c246c4060dfd58ab352a8ff",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "config.json",
                size: 23591,
                digest: "e3a2334ebf2df216742ef3ed4b784417bfffe6fc",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "configuration.json",
                size: 58,
                digest: "d24dba949ee1fe70cc810e4c4709a0bddf4e06ba",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "generation_config.json",
                size: 202,
                digest: "023756cfadf88e5bf69eefeee3e172f38c448d64",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "model-00001-of-00004.safetensors",
                size: 5_288_196_018,
                digest: "09f3e6ecb0b7af6e6a38bc8169a134c821b0924c2679b2bb8f4426ad38d032b8",
                algorithm: .sha256
            ),
            .init(
                path: "model-00002-of-00004.safetensors",
                size: 5_368_472_749,
                digest: "31dcdb1c49eebdb1505bd14e3cb33f9cf900bd2546b638f2464694ae763a033f",
                algorithm: .sha256
            ),
            .init(
                path: "model-00003-of-00004.safetensors",
                size: 5_368_324_139,
                digest: "3e66de06a1f03dade16a612a368cfce4a4c9caa4efd7d28185454384082cec03",
                algorithm: .sha256
            ),
            .init(
                path: "model-00004-of-00004.safetensors",
                size: 4_377_211_365,
                digest: "a5d0cf03519c26f8b506df6b0ba60526e5c08c8cea22d0c21ce92950e58a5422",
                algorithm: .sha256
            ),
            .init(
                path: "model.safetensors.index.json",
                size: 215_755,
                digest: "f714d295484e01790bad8b40c2ce49323d7d2598",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "preprocessor_config.json",
                size: 390,
                digest: "2ea84a437d448ff71b08df68fdd949d5cc4ebb64",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "processor_config.json",
                size: 1312,
                digest: "a3be3e79470d0a5befe0ba5247dfad8717d84529",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer.json",
                size: 19_989_343,
                digest: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4",
                algorithm: .sha256
            ),
            .init(
                path: "tokenizer_config.json",
                size: 1139,
                digest: "a068e2468cff426a9b105006e74e044030a6faf4",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "video_preprocessor_config.json",
                size: 385,
                digest: "3ba673a5ad7d4d13f54155ecd38b2a94a6dac8fe",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "vocab.json",
                size: 6_722_759,
                digest: "0aa0ce0658d60ac4a5d609f4eadb0e8e43514176",
                algorithm: .gitBlobSHA1
            )
        ]),
        .init(id: "mlx-community/Qwen3-30B-A3B-4bit", revision: "d388dead1515f5e085ef7a0431dd8fadf0886c57", files: [
            .init(
                path: "added_tokens.json",
                size: 707,
                digest: "b54f9135e44c1e81047e8d05cb027af8bc039eed",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "config.json",
                size: 1190,
                digest: "1f0afe76d38b4bc9ddb6949a0a5b88b26a2677e1",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "model-00001-of-00004.safetensors",
                size: 5_319_507_366,
                digest: "18e9a14cae093ba31a9033f065a9815d048dd46ee5b3550a4804f0c11edc5d40",
                algorithm: .sha256
            ),
            .init(
                path: "model-00002-of-00004.safetensors",
                size: 5_364_678_660,
                digest: "b4d2137faf0903ab2bdaeebda18e8ce201af08c6a07bc732ed2d437cf327e321",
                algorithm: .sha256
            ),
            .init(
                path: "model-00003-of-00004.safetensors",
                size: 5_274_790_383,
                digest: "345483f1cd9ba445a764330cccf3f5545c59bbc02f4ec38eac842f200e445ddc",
                algorithm: .sha256
            ),
            .init(
                path: "model-00004-of-00004.safetensors",
                size: 1_215_804_259,
                digest: "2d41885ffa0a1f4edd67def6208573d92afdbbf6f49eee39a13a16fb89bad956",
                algorithm: .sha256
            ),
            .init(
                path: "model.safetensors.index.json",
                size: 119_557,
                digest: "9d72b1879d37208f51e32bd1c3e6ab80be05491c",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "special_tokens_map.json",
                size: 613,
                digest: "ac23c0aaa2434523c494330aeb79c58395378103",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer.json",
                size: 11_422_654,
                digest: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4",
                algorithm: .sha256
            ),
            .init(
                path: "tokenizer_config.json",
                size: 9706,
                digest: "7345216a0785dc7086e8c245b2a9d3896ce2b756",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "vocab.json",
                size: 2_776_833,
                digest: "4783fe10ac3adce15ac8f358ef5462739852c569",
                algorithm: .gitBlobSHA1
            )
        ]),
        .init(id: "meetLog/A.X-4.0-Light-mlx-4bit", revision: "3f1bca82c1da1d4467fdc3829a5374129ea2af4e", files: [
            .init(
                path: "chat_template.jinja",
                size: 4003,
                digest: "3eb47e784d29ef1e0b15331cf1d375579d75a6f8",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "config.json",
                size: 933,
                digest: "2094b5c368b471e8495fc687d5a62fa3b4456a2f",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "generation_config.json",
                size: 130,
                digest: "055039d75e5ccfc516c104645cb6a87b2badbc12",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "model.safetensors",
                size: 4_084_101_430,
                digest: "153e40b6be89a4c7fc4a3200156d2d57036e82579658740c516a34f9d8b66085",
                algorithm: .sha256
            ),
            .init(
                path: "model.safetensors.index.json",
                size: 51751,
                digest: "88651ac0d943414c4e6e2579a979c23394d21c36",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer.json",
                size: 8_495_509,
                digest: "b787c7f58de5aafd7477aa703dc67d699dd347e2",
                algorithm: .gitBlobSHA1
            ),
            .init(
                path: "tokenizer_config.json",
                size: 1354,
                digest: "e1239298daaf4eb6d4460c7462714f5066dee8d3",
                algorithm: .gitBlobSHA1
            )
        ]),
        .init(
            id: "mlx-community/Qwen2.5-3B-Instruct-4bit",
            revision: "4f83f8f146fdf28b512a06562b671d7af4fab457",
            files: [
                .init(
                    path: "added_tokens.json",
                    size: 605,
                    digest: "482ced4679301bf287ebb310bdd1790eb4514232",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "config.json",
                    size: 785,
                    digest: "52de1c37b6e5c5f74d43973c65779cea39b4b7a7",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "model.safetensors",
                    size: 1_736_293_090,
                    digest: "f212cf6fb9923281a09c135e05d43a052ee5ef7121f5b1dc0b0fb2de80f97cfd",
                    algorithm: .sha256
                ),
                .init(
                    path: "model.safetensors.index.json",
                    size: 66290,
                    digest: "89782d927f12268bc0b4df90e22cb686a017fb22",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "special_tokens_map.json",
                    size: 613,
                    digest: "ac23c0aaa2434523c494330aeb79c58395378103",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "tokenizer.json",
                    size: 7_031_673,
                    digest: "d24314ef7f0afd1b678c2e24c767e19f24f86b0e",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "tokenizer_config.json",
                    size: 7308,
                    digest: "482ccbc1096b0e9400e86e33f189681c2aebdab9",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "vocab.json",
                    size: 2_776_833,
                    digest: "4783fe10ac3adce15ac8f358ef5462739852c569",
                    algorithm: .gitBlobSHA1
                )
            ]
        ),
        .init(
            id: "mlx-community/Qwen2.5-1.5B-Instruct-4bit",
            revision: "8b403126fc14f14cfc99bb4cfa72ecbc129ea677",
            files: [
                .init(
                    path: "added_tokens.json",
                    size: 605,
                    digest: "482ced4679301bf287ebb310bdd1790eb4514232",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "config.json",
                    size: 784,
                    digest: "d2741b5d6d48fa6f2ada841a2d6deb8a20137e5f",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "model.safetensors",
                    size: 868_628_559,
                    digest: "0979f33d1bc58afcf696d13f57977644e7b11a6f0eec3e631d8e9463d18c0717",
                    algorithm: .sha256
                ),
                .init(
                    path: "model.safetensors.index.json",
                    size: 51569,
                    digest: "87eb58d416654c6c0ef987be30f6981a3176ffae",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "special_tokens_map.json",
                    size: 613,
                    digest: "ac23c0aaa2434523c494330aeb79c58395378103",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "tokenizer.json",
                    size: 7_031_673,
                    digest: "d24314ef7f0afd1b678c2e24c767e19f24f86b0e",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "tokenizer_config.json",
                    size: 7308,
                    digest: "482ccbc1096b0e9400e86e33f189681c2aebdab9",
                    algorithm: .gitBlobSHA1
                ),
                .init(
                    path: "vocab.json",
                    size: 2_776_833,
                    digest: "4783fe10ac3adce15ac8f358ef5462739852c569",
                    algorithm: .gitBlobSHA1
                )
            ]
        )
    ] + writingCandidates
}
