load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Camara virtual de Picon: manda un video en las videollamadas en vez de la camara (codigo propio)
swift_library(
    name = "PiconVideoSource",
    module_name = "PiconVideoSource",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    deps = [
        "//submodules/TelegramVoip:TelegramVoip",
        "//submodules/TgVoipWebrtc:TgVoipWebrtc",
    ],
    visibility = [
        "//visibility:public",
    ],
)
