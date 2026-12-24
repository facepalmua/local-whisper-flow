#!/usr/bin/env python3
"""Course content. Each item is one mistake; lessons reuse it in new forms
(recognise -> correct -> build -> say), which is what makes it stick.

item = (wrong, right, gap sentence, [correct option, distractors...], why, [other accepted full answers])
Run: python3 app/tools/build-course.py   -> app/Resources/course.json
"""
import json, pathlib, re

U = []
def unit(id, title, goal, icon, color, rule, items): U.append(dict(id=id, title=title, goal=goal, icon=icon, color=color, rule=rule, items=items))

unit("if", "If, not “in case”", "Use “if” for conditions, with the present tense", "arrow.triangle.branch", "blue",
 "Use “if” for a condition: if A happens, B happens. After “if”, “when”, “once” and “until”, use the present tense, even about the future: “If they reply, I’ll call you.” Keep “in case” for a precaution: “Take a backup in case something breaks.”", [
 ("In case you will need help, call me.", "If you need help, call me.", "___ help, call me.", ["If you need", "In case you will need", "If you will need"], "A condition takes “if” + present.", ["Call me if you need help."]),
 ("If the client will approve it, we'll launch on Friday.", "If the client approves it, we'll launch on Friday.", "If the client ___ it, we'll launch on Friday.", ["approves", "will approve", "would approve"], "No “will” right after “if”.", []),
 ("When I will finish, I'll send you the link.", "When I finish, I'll send you the link.", "When I ___, I'll send you the link.", ["finish", "will finish", "would finish"], "After “when”, use the present.", ["I'll send you the link when I finish."]),
 ("Take a backup if something breaks.", "Take a backup in case something breaks.", "Take a backup ___ something breaks.", ["in case", "if", "when"], "You do it before, as a precaution: this is the real “in case”.", []),
 ("In case we had more time, we would test it.", "If we had more time, we would test it.", "___ more time, we would test it.", ["If we had", "In case we had", "If we would have"], "Imaginary now: “if” + past, then “would”.", ["We would test it if we had more time."]),
 ("Once the design will be ready, we can start.", "Once the design is ready, we can start.", "Once the design ___ ready, we can start.", ["is", "will be", "would be"], "After “once”, use the present.", ["We can start once the design is ready."]),
 ("I'll wait until they will answer.", "I'll wait until they answer.", "I'll wait until they ___.", ["answer", "will answer", "would answer"], "After “until”, use the present.", []),
 ("If I would be you, I would ask first.", "If I were you, I would ask first.", "If I ___ you, I would ask first.", ["were", "would be", "will be"], "“Would” goes in the result, not after “if”.", ["If I was you, I would ask first.", "I would ask first if I were you."]),
 ("In case the page is slow, check the images.", "If the page is slow, check the images.", "___ the page is slow, check the images.", ["If", "In case", "In the case"], "You check only when it is slow: a condition.", ["Check the images if the page is slow."]),
 ("If they would have told us, we would have fixed it.", "If they had told us, we would have fixed it.", "If they ___ us, we would have fixed it.", ["had told", "would have told", "would tell"], "Imaginary past: “if” + had + third form.", ["We would have fixed it if they had told us."]),
 ("Unless you will object, I'll merge it today.", "Unless you object, I'll merge it today.", "Unless you ___, I'll merge it today.", ["object", "will object", "would object"], "“Unless” works like “if not”: present tense.", ["I'll merge it today unless you object."]),
 ("Even if it will take a week, it's worth it.", "Even if it takes a week, it's worth it.", "Even if it ___ a week, it's worth it.", ["takes", "will take", "would take"], "“Even if” also takes the present.", ["It's worth it even if it takes a week."]),
])

unit("agree", "One does, many do", "Match the verb to its subject", "equal.circle.fill", "green",
 "Find the real subject, then choose the verb. One thing: “the plugin works”. Many things: “the plugins work”. “People” is always plural. “Everyone”, “nobody” and “each” are singular. Say “there are” before a plural.", [
 ("People is waiting for an update.", "People are waiting for an update.", "People ___ waiting for an update.", ["are", "is", "was"], "“People” is plural.", []),
 ("The agents knows how to do it.", "The agents know how to do it.", "The agents ___ how to do it.", ["know", "knows", "is knowing"], "Many agents: no “s” on the verb.", []),
 ("There's a few things we need to fix.", "There are a few things we need to fix.", "___ a few things we need to fix.", ["There are", "There's", "It is"], "Plural after it, so “there are”.", ["There are a few things to fix."]),
 ("She still have the old version.", "She still has the old version.", "She still ___ the old version.", ["has", "have", "having"], "He, she, it: “has”.", []),
 ("Everyone have access to the board.", "Everyone has access to the board.", "Everyone ___ access to the board.", ["has", "have", "are having"], "“Everyone” is singular.", []),
 ("They was working on it yesterday.", "They were working on it yesterday.", "They ___ working on it yesterday.", ["were", "was", "is"], "We, you, they: “were”.", []),
 ("All of the parts is moving together.", "All of the parts are moving together.", "All of the parts ___ moving together.", ["are", "is", "was"], "The subject is “parts”: plural.", ["All the parts are moving together."]),
 ("The plugin that break the site is old.", "The plugin that breaks the site is old.", "The plugin that ___ the site is old.", ["breaks", "break", "are breaking"], "“That” points to one plugin: “breaks”.", []),
 ("The links that doesn't work are at the bottom.", "The links that don't work are at the bottom.", "The links that ___ work are at the bottom.", ["don't", "doesn't", "isn't"], "“That” points to many links: “don’t”.", []),
 ("One of the pages are missing.", "One of the pages is missing.", "One of the pages ___ missing.", ["is", "are", "were"], "The subject is “one”.", []),
 ("The list of tasks are too long.", "The list of tasks is too long.", "The list of tasks ___ too long.", ["is", "are", "were"], "The subject is “list”, not “tasks”.", []),
 ("It depend on the budget.", "It depends on the budget.", "It ___ on the budget.", ["depends", "depend", "is depend"], "He, she, it: add “s”.", []),
])

unit("articles", "A, the, or nothing", "Put small words where English needs them", "textformat.abc", "teal",
 "First mention of one thing: “a” or “an”. We both know which one: “the”. Company and product names, and general things in the plural, take nothing: “WordPress”, “clients like fast websites”.", [
 ("We don't have About page.", "We don't have an About page.", "We don't have ___ page.", ["an About", "About", "a About"], "One page, first mention: “an” before a vowel sound.", []),
 ("I found it in the GitHub.", "I found it in GitHub.", "I found it in ___.", ["GitHub", "the GitHub", "a GitHub"], "Product names take no article.", ["I found it on GitHub."]),
 ("I need answer from design team.", "I need an answer from the design team.", "I need ___ from the design team.", ["an answer", "answer", "the answers"], "Some answer (“an”) from a team we know (“the”).", []),
 ("I'm big fan of simple tools.", "I'm a big fan of simple tools.", "I'm ___ of simple tools.", ["a big fan", "big fan", "the big fan"], "One of many fans: “a”.", []),
 ("She is SEO specialist.", "She is an SEO specialist.", "She is ___ specialist.", ["an SEO", "SEO", "a SEO"], "Jobs need “a” or “an”. “SEO” starts with the sound “es”.", []),
 ("The websites need a good hosting.", "Websites need good hosting.", "Websites need ___.", ["good hosting", "a good hosting", "the good hosting"], "“Hosting” can’t be counted, so no “a”.", []),
 ("Can you open first link in email?", "Can you open the first link in the email?", "Can you open ___ in the email?", ["the first link", "first link", "a first link"], "“First”, “last” and “same” take “the”.", []),
 ("We follow same process every time.", "We follow the same process every time.", "We follow ___ every time.", ["the same process", "same process", "a same process"], "Always “the same”.", []),
 ("It was good idea.", "It was a good idea.", "It was ___.", ["a good idea", "good idea", "the good idea"], "One idea of many: “a”.", []),
 ("The Google changed the rules again.", "Google changed the rules again.", "___ changed the rules again.", ["Google", "The Google", "A Google"], "Company names take no article.", []),
 ("Traffic changes over the time.", "Traffic changes over time.", "Traffic changes ___.", ["over time", "over the time", "over a time"], "“Over time” is a fixed phrase.", []),
 ("We have meeting in a hour.", "We have a meeting in an hour.", "We have a meeting in ___.", ["an hour", "a hour", "hour"], "“Hour” starts with a vowel sound: silent “h”.", []),
])

unit("questions", "Questions, and questions inside sentences", "Swap the order only in a direct question", "questionmark.bubble.fill", "violet",
 "Direct question: helper verb first. “Why can’t we launch?” Question inside a sentence: normal order. “I don’t know why we can’t launch.” The same goes for “what it is”, “how it works”, “where the file is”.", [
 ("Why we can't use this plugin?", "Why can't we use this plugin?", "Why ___ use this plugin?", ["can't we", "we can't", "we don't can"], "Direct question: helper before subject.", []),
 ("Do you know what is headless?", "Do you know what headless is?", "Do you know what ___?", ["headless is", "is headless", "does headless"], "Inside a sentence, normal order.", []),
 ("What it means?", "What does it mean?", "What ___?", ["does it mean", "it means", "it does mean"], "No helper verb yet, so add “does”.", []),
 ("I don't know what should we do.", "I don't know what we should do.", "I don't know what ___ do.", ["we should", "should we", "do we should"], "Inside a sentence, normal order.", []),
 ("How long it takes?", "How long does it take?", "How long ___?", ["does it take", "it takes", "is it take"], "Add “does”, and the verb loses its “s”.", []),
 ("Can you tell me where is the file?", "Can you tell me where the file is?", "Can you tell me where ___?", ["the file is", "is the file", "does the file"], "The polite start is already the question.", []),
 ("Why it is so slow?", "Why is it so slow?", "Why ___ so slow?", ["is it", "it is", "does it"], "Direct question: “is” first.", []),
 ("What is this meeting is about?", "What is this meeting about?", "What is ___?", ["this meeting about", "this meeting is about", "about this meeting is"], "One “is” is enough.", []),
 ("Explain me how does it work.", "Explain to me how it works.", "Explain to me how ___.", ["it works", "does it work", "works it"], "Say “explain to me”, then normal order.", ["Explain how it works to me."]),
 ("Who did break the site?", "Who broke the site?", "Who ___ the site?", ["broke", "did break", "did broke"], "“Who” is the subject, so no “did”.", []),
 ("How hard is to build it?", "How hard is it to build?", "How hard ___ to build?", ["is it", "is", "it is"], "English needs “it” here.", ["How hard is it to build it?"]),
 ("I wonder why did they leave.", "I wonder why they left.", "I wonder why ___.", ["they left", "did they leave", "they did left"], "Inside a sentence there is no “did”.", []),
])

unit("verbs", "Verb partners", "Choose “to do”, “doing” or “do” after a verb", "link", "coral",
 "The first verb decides the form of the second. Want, need, decide + to do. Start, avoid, require + doing. Let, make, help + do. The negative is “not to do”: “I decided not to change it.” Short objects go in the middle: “set it up”.", [
 ("I decided to do not change it.", "I decided not to change it.", "I decided ___ it.", ["not to change", "to do not change", "to not changing"], "“Not” goes before “to”.", []),
 ("How do I set up it?", "How do I set it up?", "How do I ___?", ["set it up", "set up it", "it set up"], "“It” goes in the middle.", []),
 ("Let the team to decide.", "Let the team decide.", "Let the team ___.", ["decide", "to decide", "deciding"], "“Let” someone “do”, without “to”.", []),
 ("This will prevent bots to crawl the site.", "This will prevent bots from crawling the site.", "This will prevent bots ___ the site.", ["from crawling", "to crawl", "crawl"], "Prevent someone from doing.", ["This will stop bots from crawling the site."]),
 ("It requires to rebuild everything.", "It requires rebuilding everything.", "It requires ___ everything.", ["rebuilding", "to rebuild", "rebuild"], "“Require” + doing.", []),
 ("I suggest you to use our version.", "I suggest you use our version.", "I suggest ___ our version.", ["you use", "you to use", "you using"], "Suggest that someone do something, no “to”.", ["I suggest using our version.", "I suggest that you use our version."]),
 ("We need to stop to waste time.", "We need to stop wasting time.", "We need to stop ___ time.", ["wasting", "to waste", "waste"], "“Stop” + doing means the action ends.", []),
 ("I'm looking forward to see it.", "I'm looking forward to seeing it.", "I'm looking forward to ___ it.", ["seeing", "see", "have seen"], "This “to” is a preposition, so + “-ing”.", []),
 ("I want that you check it.", "I want you to check it.", "I want ___ it.", ["you to check", "that you check", "you check"], "Want someone to do something.", []),
 ("It allows to save time.", "It lets us save time.", "It ___ time.", ["lets us save", "allows to save", "lets us to save"], "Allow someone to do, or simply let someone do.", ["It allows us to save time.", "It saves time.", "It saves us time."]),
 ("We used to working like that.", "We used to work like that.", "We used to ___ like that.", ["work", "working", "worked"], "A past habit: “used to” + do.", []),
 ("Please turn off it.", "Please turn it off.", "Please ___.", ["turn it off", "turn off it", "it turn off"], "“It” goes in the middle.", []),
])

unit("prepositions", "Small words, natural phrases", "Learn the phrase, not the single word", "puzzlepiece.extension.fill", "amber",
 "Prepositions rarely translate word for word. Learn them as part of a phrase: in my opinion, on the website, at the same time, pay attention to, depend on. Swap heavy phrases for short ones: “about” instead of “related to”.", [
 ("For my opinion, it's ready.", "In my opinion, it's ready.", "___ my opinion, it's ready.", ["In", "For", "On"], "Fixed phrase: “in my opinion”.", []),
 ("Look on this page.", "Look at this page.", "Look ___ this page.", ["at", "on", "to"], "Look at something.", []),
 ("Nobody paid attention for it.", "Nobody paid attention to it.", "Nobody paid attention ___ it.", ["to", "for", "on"], "Pay attention to something.", []),
 ("I found it in the internet.", "I found it on the internet.", "I found it ___.", ["on the internet", "in the internet", "in internet"], "On the internet, on the website, on the page.", ["I found it online."]),
 ("Let's do one page per time.", "Let's do one page at a time.", "Let's do one page ___.", ["at a time", "per time", "in a time"], "Fixed phrase: “one at a time”.", []),
 ("How much tasks are left?", "How many tasks are left?", "How ___ are left?", ["many tasks", "much tasks", "much task"], "You can count tasks, so “many”.", []),
 ("Thanks for the feedbacks.", "Thanks for the feedback.", "Thanks for the ___.", ["feedback", "feedbacks", "feedback's"], "Feedback, information and advice have no plural.", []),
 ("It depends from the client.", "It depends on the client.", "It depends ___ the client.", ["on", "from", "of"], "Depend on something.", []),
 ("I'll finish it until Friday.", "I'll finish it by Friday.", "I'll finish it ___ Friday.", ["by", "until", "to"], "A deadline is “by”. “Until” means all the time up to then.", []),
 ("We chose one tool above another.", "We chose one tool over another.", "We chose one tool ___ another.", ["over", "above", "upon"], "Choose one over another.", []),
 ("It's the same like before.", "It's the same as before.", "It's the same ___ before.", ["as", "like", "than"], "The same as.", []),
 ("I have a question related to the budget.", "I have a question about the budget.", "I have a question ___ the budget.", ["about", "related to", "for"], "“About” is shorter and more natural.", []),
])

unit("tense", "Now, already, and “be”", "Choose the right time and never drop “be”", "clock.fill", "blue",
 "Happening now needs “be”: “the team is working”. A result that matters now: “I’ve already sent it”. A finished time (yesterday, last week): past simple. For states like have, know and need, use the simple form: “tools we have”.", [
 ("The team working on it now.", "The team is working on it now.", "The team ___ on it now.", ["is working", "working", "work"], "Happening now: “be” + “-ing”.", []),
 ("I already sent it two times this week, check it.", "I've already sent it twice this week, so please check it.", "I've already ___ this week.", ["sent it twice", "send it twice", "sended it two times"], "“Already”, result now: have + third form.", ["I have already sent it twice this week, please check it."]),
 ("I have sent it yesterday.", "I sent it yesterday.", "I ___ it yesterday.", ["sent", "have sent", "was sent"], "“Yesterday” is finished: past simple.", []),
 ("We are having three tools for that.", "We have three tools for that.", "We ___ three tools for that.", ["have", "are having", "having"], "Owning is a state, so no “-ing”.", []),
 ("The site almost ready.", "The site is almost ready.", "The site ___ almost ready.", ["is", "be", "has"], "Every sentence needs a verb: “is”.", ["The site's almost ready."]),
 ("I work here since 2020.", "I've worked here since 2020.", "I ___ here since 2020.", ["have worked", "work", "am working"], "Started in the past and still true: present perfect.", ["I've been working here since 2020."]),
 ("He didn't came to the call.", "He didn't come to the call.", "He didn't ___ to the call.", ["come", "came", "comes"], "“Did” already shows the past.", []),
 ("It was showed three times.", "It was shown three times.", "It was ___ three times.", ["shown", "showed", "show"], "Show, showed, shown.", []),
 ("Google changing the rules very fast.", "Google is changing the rules very fast.", "Google ___ the rules very fast.", ["is changing", "changing", "change"], "Happening now: don’t drop “is”.", []),
 ("Did you finished the report?", "Did you finish the report?", "Did you ___ the report?", ["finish", "finished", "finishing"], "“Did” + base form.", ["Have you finished the report?"]),
 ("They blocked right now.", "They are blocked right now.", "They ___ right now.", ["are blocked", "blocked", "are block"], "A state now: “be” + third form.", []),
 ("I'm not agree with this plan.", "I don't agree with this plan.", "I ___ with this plan.", ["don't agree", "'m not agree", "not agree"], "“Agree” is a verb, so “don’t agree”.", ["I disagree with this plan."]),
])

unit("clear", "Speak clearly, land the point", "Fewer fillers, one point per sentence", "megaphone.fill", "pink",
 "Say the point first, then one reason, then stop. A silent second sounds more confident than “like” or “you know”. Replace “super” and “that’s like” with a precise word, or with nothing.", [
 ("It's like, you know, like a big problem.", "It's a big problem.", "It's ___.", ["a big problem", "like a big problem", "like, you know, a big problem"], "Remove the filler: the sentence gets stronger.", []),
 ("So basically what I'm trying to say is we need more time.", "We need more time.", "___ more time.", ["We need", "I'm trying to say we need", "So basically we need"], "Start with the point.", []),
 ("That's super important.", "That's really important.", "That's ___ important.", ["really", "super", "super very"], "Vary “super”: really, very, extremely.", ["That's very important.", "That's extremely important.", "That's important."]),
 ("I guess that maybe we probably should wait.", "I think we should wait.", "___ we should wait.", ["I think", "I guess that maybe", "Probably maybe"], "One soft word is enough.", ["We should wait."]),
 ("This is complete nonsense.", "I see it differently.", "I ___.", ["see it differently", "say it's nonsense", "don't see nothing"], "Disagree with the idea without attacking it.", ["I disagree."]),
 ("I want to receive your approval on that.", "Can you approve this today?", "Can you ___ today?", ["approve this", "receive approval on this", "make approval"], "End with a clear request and a time.", ["Could you approve this today?"]),
 ("My recommendation, it is that we wait.", "I recommend waiting until Monday.", "I recommend ___ until Monday.", ["waiting", "to wait", "that waiting"], "One strong verb beats a noun phrase.", ["I recommend that we wait until Monday.", "I recommend we wait until Monday."]),
 ("The reason why is because it's faster.", "I chose it because it's faster.", "I chose it ___ it's faster.", ["because", "the reason why is because", "by reason"], "One “because” is enough.", []),
 ("Do you understand what I am saying?", "Does that make sense?", "Does that ___?", ["make sense", "understand", "have sense"], "A friendlier way to check.", []),
 ("I am stuck because of a different kind of reasons.", "I'm blocked by two things.", "I'm blocked ___ two things.", ["by", "of", "from"], "Give a number, then name them.", ["I'm blocked on two things."]),
 ("Let me finish with this, so, yeah.", "To sum up, we launch on Friday.", "To ___, we launch on Friday.", ["sum up", "sum", "summary"], "Finish with the decision, then stop.", ["In short, we launch on Friday."]),
 ("I don't know nothing about it.", "I'm not sure, but I'll find out today.", "I'm not sure, but ___ today.", ["I'll find out", "I find out", "I'll find"], "Say what you will do next.", ["I'm not sure, but I will find out today."]),
])

# Items whose correction can't be guessed from the wrong sentence: never ask to retype them.
FREE = {("clear", i) for i in (1, 4, 5, 6, 8, 9, 10, 11)} | {("tense", 1)}

def ex(kind, it, uid, i):
    wrong, right, gap, opts, why, accept = it
    if kind == "fix" and (uid, i) in FREE: kind = "build"
    if kind == "choose":
        k = i % 3
        return dict(kind=kind, prompt=gap, answer=opts[0], options=opts[1:1 + k] + [opts[0]] + opts[1 + k:], why=why)
    if kind == "fix": return dict(kind=kind, prompt=wrong, answer=right, accept=accept, why=why)
    if kind == "build":
        have = set(re.findall(r"[\w'’]+", right.lower()))
        extra = [w for w in re.findall(r"[\w'’]+", " ".join(opts[1:]) + " " + wrong) if w.lower() not in have]
        return dict(kind=kind, prompt="", answer=right, extra=list(dict.fromkeys(w.lower() if w not in ("SEO", "GitHub") else w for w in extra))[:2], why=why)
    return dict(kind=kind, prompt="", answer=right, why=why)

PLAN = [("Spot it", [("choose", n) for n in range(6)] + [("listen", 0), ("speak", 1)]),
        ("Fix it", [("fix", 0), ("build", 1), ("fix", 2), ("build", 3), ("choose", 6), ("choose", 7), ("fix", 4), ("listen", 5)]),
        ("Build it", [("choose", 8), ("choose", 9), ("build", 6), ("fix", 7), ("listen", 8), ("build", 9), ("fix", 5), ("speak", 6)]),
        ("Say it", [("choose", 10), ("choose", 11), ("fix", 10), ("speak", 8), ("build", 11), ("speak", 10), ("fix", 8), ("speak", 11)])]

units = []
for u in U:
    its = u.pop("items")
    assert len(its) == 12, u["id"]
    lessons = [dict(id=f"{u['id']}-{n + 1}", title=t, exercises=[ex(k, its[i], u["id"], i) for k, i in p]) for n, (t, p) in enumerate(PLAN)]
    units.append(dict(u, examples=[dict(said=a[0], better=a[1]) for a in its[:3]], lessons=lessons))
out = pathlib.Path(__file__).resolve().parent.parent / "Resources" / "course.json"
out.write_text(json.dumps(dict(title="Clear English for work", units=units), ensure_ascii=False, indent=1) + "\n")
print(len(units), "units", sum(len(u["lessons"]) for u in units), "lessons", sum(len(l["exercises"]) for u in units for l in u["lessons"]), "exercises")
