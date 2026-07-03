import Foundation

struct DrillItem: Hashable {
    let target: String   // word or short phrase to say
    let ipa: String
    let tip: String
}

struct DrillCategory: Identifiable, Hashable {
    let id: String
    let name: String
    let phoneme: String
    let items: [DrillItem]
}

/// Bundled Ukrainian→English minimal-pair drills. Static, deterministic, no LLM.
enum DrillContent {
    static let categories: [DrillCategory] = [
        DrillCategory(id: "th_voiceless", name: "TH (voiceless) — think, not sink", phoneme: "/θ/", items: [
            DrillItem(target: "think", ipa: "θɪŋk", tip: "Tongue tip lightly between your teeth, push air out — no voice."),
            DrillItem(target: "thin", ipa: "θɪn", tip: "Not 'tin' or 'sin' — tongue between teeth."),
            DrillItem(target: "three", ipa: "θriː", tip: "Start with the tongue between the teeth, then glide to 'r'."),
            DrillItem(target: "thing", ipa: "θɪŋ", tip: "'th' then a nasal '-ng'."),
            DrillItem(target: "month", ipa: "mʌnθ", tip: "End with the teeth-tongue 'th'."),
            DrillItem(target: "thank you", ipa: "θæŋk juː", tip: "'th' not 't' at the start."),
        ]),
        DrillCategory(id: "th_voiced", name: "TH (voiced) — this, not dis", phoneme: "/ð/", items: [
            DrillItem(target: "this", ipa: "ðɪs", tip: "Tongue between teeth but with voice — feel the buzz."),
            DrillItem(target: "that", ipa: "ðæt", tip: "Voiced 'th', not 'dat'."),
            DrillItem(target: "they", ipa: "ðeɪ", tip: "Not 'day' — tongue touches the teeth."),
            DrillItem(target: "brother", ipa: "ˈbrʌðər", tip: "The middle 'th' is voiced."),
            DrillItem(target: "weather", ipa: "ˈwɛðər", tip: "Voiced 'th' in the middle."),
            DrillItem(target: "there", ipa: "ðɛər", tip: "Voiced 'th', not 'zere' or 'dere'."),
        ]),
        DrillCategory(id: "w_v", name: "W vs V — west, not vest", phoneme: "/w/ vs /v/", items: [
            DrillItem(target: "west", ipa: "wɛst", tip: "Round your lips, no teeth — 'w' is not 'v'."),
            DrillItem(target: "vest", ipa: "vɛst", tip: "Top teeth on bottom lip for 'v'."),
            DrillItem(target: "wine", ipa: "waɪn", tip: "Lips rounded, no teeth."),
            DrillItem(target: "vine", ipa: "vaɪn", tip: "Teeth on lip — buzzed 'v'."),
            DrillItem(target: "very", ipa: "ˈvɛri", tip: "Start with teeth on lip, not rounded lips."),
            DrillItem(target: "would", ipa: "wʊd", tip: "Rounded lips, no teeth contact."),
        ]),
        DrillCategory(id: "vowel_length", name: "Vowel length — ship vs sheep", phoneme: "/ɪ/ vs /iː/", items: [
            DrillItem(target: "ship", ipa: "ʃɪp", tip: "Short, relaxed 'i'."),
            DrillItem(target: "sheep", ipa: "ʃiːp", tip: "Long, tense 'ee' — smile."),
            DrillItem(target: "live", ipa: "lɪv", tip: "Short 'i' (the verb)."),
            DrillItem(target: "leave", ipa: "liːv", tip: "Long 'ee'."),
            DrillItem(target: "full", ipa: "fʊl", tip: "Short 'u'."),
            DrillItem(target: "fool", ipa: "fuːl", tip: "Long 'oo'."),
        ]),
        DrillCategory(id: "r", name: "R — the English 'r'", phoneme: "/r/", items: [
            DrillItem(target: "red", ipa: "rɛd", tip: "Curl the tongue back; do NOT tap or roll it."),
            DrillItem(target: "right", ipa: "raɪt", tip: "Soft, un-rolled 'r'."),
            DrillItem(target: "car", ipa: "kɑːr", tip: "Light 'r' at the end (or silent in some accents)."),
            DrillItem(target: "world", ipa: "wɜːrld", tip: "'w' then a curled 'r' — hard cluster, go slow."),
            DrillItem(target: "problem", ipa: "ˈprɒbləm", tip: "Un-rolled 'r' after 'p'."),
            DrillItem(target: "sorry", ipa: "ˈsɒri", tip: "Single soft 'r', not rolled."),
        ]),
        DrillCategory(id: "ng", name: "NG ending — thing, not thin", phoneme: "/ŋ/", items: [
            DrillItem(target: "thing", ipa: "θɪŋ", tip: "Back of tongue up; no hard 'g' at the end."),
            DrillItem(target: "working", ipa: "ˈwɜːrkɪŋ", tip: "'-ing' is a soft nasal, not 'workin-g'."),
            DrillItem(target: "meeting", ipa: "ˈmiːtɪŋ", tip: "Soft '-ng' ending."),
            DrillItem(target: "morning", ipa: "ˈmɔːrnɪŋ", tip: "Don't drop the 'g' sound to 'mornin'."),
            DrillItem(target: "long", ipa: "lɒŋ", tip: "Nasal ending, no hard 'g'."),
            DrillItem(target: "planning", ipa: "ˈplænɪŋ", tip: "Soft '-ng'."),
        ]),
        DrillCategory(id: "stress", name: "Word stress — business words", phoneme: "stress", items: [
            DrillItem(target: "develop", ipa: "dɪˈvɛləp", tip: "Stress the SECOND syllable: de-VEL-op."),
            DrillItem(target: "manage", ipa: "ˈmænɪdʒ", tip: "Stress the FIRST: MAN-age."),
            DrillItem(target: "analysis", ipa: "əˈnæləsɪs", tip: "Stress the SECOND: a-NAL-y-sis."),
            DrillItem(target: "colleague", ipa: "ˈkɒliːg", tip: "Stress the FIRST: COL-league."),
            DrillItem(target: "schedule", ipa: "ˈskɛdʒuːl", tip: "Stress the FIRST syllable."),
            DrillItem(target: "prioritize", ipa: "praɪˈɒrɪtaɪz", tip: "Stress the SECOND: pri-OR-i-tize."),
        ]),
    ]
}
