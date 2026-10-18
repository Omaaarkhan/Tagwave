/// Entry point, kept apart from `TagwaveApp` so test harnesses can compile the app's views with their own main.
@main
enum TagwaveMain {
    static func main() {
        TagwaveApp.main()
    }
}
