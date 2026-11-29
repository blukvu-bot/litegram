// При сборке в GitHub Actions этот файл перезаписывается значениями из
// GitHub Secrets (TG_API_ID, TG_API_HASH). Если секреты не заданы,
// приложение при первом запуске само спросит api_id и api_hash.
enum Secrets {
    static let apiId = 0
    static let apiHash = ""
}
