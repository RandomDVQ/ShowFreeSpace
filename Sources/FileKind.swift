import Foundation

enum FileKind: String, CaseIterable, Sendable {
    case llm = "Веса LLM"
    case model = "Веса модели"
    case ollama = "Данные Ollama"
    case video = "Видео"
    case audio = "Музыка / аудио"
    case image = "Изображение"
    case archive = "Архив"
    case disk = "Диск / образ"
    case document = "Документ"
    case database = "База данных"
    case other = "Другое"

    static func guess(_ url: URL) -> FileKind {
        let path = url.path.lowercased()
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        let llmPath = ["/lm studio/", "/.lmstudio/", "/.cache/lm-studio/", "/models--",
                       "/llm/", "/gguf/", "/text-generation-webui/", "/.ollama/"].contains {
            path.contains($0)
        }
        let llmName = ["qwen", "llama", "mistral", "mixtral", "gemma", "deepseek", "gpt-oss", "phi-",
                       "model-000", "pytorch_model"].contains { name.contains($0) }
        if path.contains("/.ollama/models/blobs/") && name.hasPrefix("sha256-") { return .ollama }
        if ["gguf", "ggml"].contains(ext) { return .llm }
        if ["safetensors", "onnx", "pt", "pth", "ckpt", "mlx", "tflite", "pb"].contains(ext) {
            return llmPath || llmName ? .llm : .model
        }
        if ext == "bin" && (llmPath || llmName) { return .llm }
        switch ext {
        case "mov", "mp4", "m4v", "mkv", "avi", "webm", "mpeg", "mpg", "ts", "m2ts", "mts", "wmv", "flv", "3gp": return .video
        case "mp3", "m4a", "aac", "wav", "flac", "alac", "aiff", "aif", "ogg", "opus", "wma", "caf", "mka": return .audio
        case "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "webp", "gif", "psd", "raw", "dng", "cr2", "nef": return .image
        case "zip", "rar", "7z", "tar", "gz", "xz", "bz2", "zst", "tgz", "tbz2": return .archive
        case "dmg", "iso", "img", "ipsw", "vmdk", "vdi", "vhd", "vhdx", "qcow2", "sparseimage": return .disk
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "csv", "rtf", "epub": return .document
        case "db", "sqlite", "sqlite3", "duckdb", "sql", "mdf", "ndf", "ldf", "1cd", "dt": return .database
        default: return .other
        }
    }
}
