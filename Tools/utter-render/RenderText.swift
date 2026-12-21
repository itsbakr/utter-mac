import UtterCore

/// Fictional dictation for a neighborhood photo show. The renderer never reads a user's history.
struct SampleTake {
    enum App: String {
        case notes = "Notes", messages = "Messages", mail = "Mail", safari = "Safari"

        var bundleID: String {
            switch self {
            case .notes: "com.apple.Notes"
            case .messages: "com.apple.MobileSMS"
            case .mail: "com.apple.mail"
            case .safari: "com.apple.Safari"
            }
        }

        var style: AppStyle {
            switch self {
            case .messages: .chat
            case .mail: .email
            default: .general
            }
        }
    }

    let app: App
    let text: String
    let raw: String

    init(_ app: App, _ text: String, raw: String? = nil) {
        self.app = app
        self.text = text
        self.raw = raw ?? text
    }

    static let earlier: [SampleTake] = [
        SampleTake(.messages, "Can we meet at the library after lunch? I have the prints."),
        SampleTake(.notes, "Try a black frame with a warm white mat for the two harbor photos."),
        SampleTake(.safari, "How do I export a photo for a large canvas print?"),
        SampleTake(.mail, "Would the gallery be free on Saturday morning? Our club could use an extra hour to hang the prints."),
        SampleTake(.notes, "Save a copy of each photo in the shared album before cropping it for the poster."),
        SampleTake(.messages, "The light is perfect right now. See you by the pier!"),
        SampleTake(.safari, "What time is low tide this Saturday?"),
        SampleTake(.notes, "Ask the library if we can borrow a projector for the opening night slideshow."),
        SampleTake(.mail, "Thanks for lending us the display boards. We'll bring them back to the studio on Monday."),
        SampleTake(.messages, "I can bring coffee. Does anyone need a ride?"),
        SampleTake(.notes, "Add the photo walk to the calendar and link to the route map."),
        SampleTake(.mail, "Could you send the wide version of the lighthouse photo? We have room for it above the guest book."),
    ]

    static let longNote = SampleTake(.notes, """
        Start the Harborlight exhibit with the panorama of the bay at sunrise. The first few frames should show the         fishing boats leaving the docks, then the ferry crossing the channel just as the fog lifts.

        The middle wall is for portraits. Hang the black and white prints in pairs with a little space for captions         and a short note from each photographer. Make sure the labels are low enough for children to read.

        The last room should feel like a walk home at dusk. Use the pictures of the market closing, the bridge lights         reflected in the water and the little red bicycle outside the bakery. Invite visitors to mark their favorite         viewpoint on the map by the door and leave a suggestion for the next photo walk.
        """, raw: """
        Start the harbor light exhibit with the panorama of the bay at sunrise. The first few frames should show the         fishing boats leaving the docks, then the ferry crossing the channel just as the fog lifts. The middle wall         is for portraits. Hang the black and white prints in pairs with a little space for captions and a short note         from each photographer. Make sure the labels are low enough for children to read. The last room should feel         like a walk home at dusk. Use the pictures of the market closing, the bridge lights reflected in the water and         the little red bicycle outside the bakery. Invite visitors to mark their favorite viewpoint on the map by the         door and leave a suggestion for the next photo walk.
        """)

    static let today: [SampleTake] = [
        SampleTake(.notes, "Pack the camera bag with a spare battery, two memory cards and a lens cloth."),
        SampleTake(.messages, "The new posters look great in the window!"),
        SampleTake(.safari, "How much space should I leave between framed photos on a gallery wall?"),
        SampleTake(.mail, "The prints are ready to collect. Could you pick them up on your way to the gallery?"),
        SampleTake(.notes, "For the workshop, bring a tripod and a few examples of the same scene at different shutter speeds."),
        SampleTake(.mail, """
            Thanks for helping with the photo show! Could you export the final poster as a PDF and send it to the print shop?

            We'll put a copy in the library and another by the café entrance.
            """, raw: "Thanks for helping with the photo show. Um, could you export the final poster as a PDF and send it to the print shop? We'll put a copy in the library and another by the café entrance."),
        SampleTake(.messages, "Absolutely!"),
        SampleTake(.notes, "Open the slideshow with the lighthouse at sunrise. End with the same view after dark."),
        SampleTake(.messages, "Meet by the blue doors at six. I'll bring the extra frames."),
        SampleTake(.mail, "The gallery is booked for Saturday. Feel free to invite a friend to the photo walk."),
    ]
}
