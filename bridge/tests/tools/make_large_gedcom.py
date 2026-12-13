#!/usr/bin/env python3
"""Generates a large synthetic GEDCOM 5.5.1 file for exercising whole-project searches
(fhBridge.findText and friends) on a project the size of the one in issue #193.

Defaults match that project: ~110,000 individuals, about 60,000 families in four generations, ~2,100 sources, ~7,400
media records, with notes on events, notes on citations, citation transcriptions and shared
notes. Output is deterministic for a given --seed, so runs are comparable.

Planted phrases (counts are written to the manifest next to the .ged) let a run check that a
search finds exactly what is there:
  FH Bridge 2.4.0      rare, in a few inline event notes and a few shared notes
  Zebulon-Quartermain  rare surname-like token in transcriptions and source titles
  census enumerator    common phrase in many notes
  Smith & Sons         text with an ampersand (the rich-text path)

Usage: make_large_gedcom.py OUTPUT.ged [--people N] [--seed N]
"""
import argparse
import json
import random

FIRST_M = "James John William Thomas George Henry Charles Edward Arthur Frederick Albert Walter Joseph Robert Samuel".split()
FIRST_F = "Mary Elizabeth Sarah Ann Jane Emma Alice Margaret Florence Annie Ellen Hannah Eliza Martha Lucy".split()
SURNAMES = ("Smith Jones Taylor Brown Williams Wilson Johnson Davies Robinson Wright Thompson Evans Walker White "
            "Roberts Green Hall Wood Jackson Clarke Turner Hill Moore Cooper Ward Morris Baker Harris King Lee").split()
PLACES = ["Leeds, Yorkshire, England", "Bristol, Gloucestershire, England", "Cardiff, Glamorgan, Wales",
          "Glasgow, Lanarkshire, Scotland", "Dublin, Ireland", "Manchester, Lancashire, England",
          "Norwich, Norfolk, England", "Exeter, Devon, England", "York, Yorkshire, England",
          "Swansea, Glamorgan, Wales", "Belfast, Antrim, Ireland", "Ottawa, Ontario, Canada"]
OCCUPATIONS = "labourer farmer miner weaver clerk baker carpenter servant blacksmith teacher seamstress".split()
WORDS = ("the of and a in to was his her family household lived at house street parish church record entry "
         "baptised married buried born died daughter son wife husband widow brother sister witness noted "
         "found register page volume according to later moved farm cottage lodger visitor servant boarder "
         "listed under name spelled differently possibly same person see also correspondence letter will probate "
         "inherited sold bought tenant landlord mill works shop trade apprentice master").split()
FACTS = [("RESI", True), ("OCCU", True), ("CENS", True), ("EDUC", False), ("EMIG", False), ("IMMI", False)]


def sentence(rng, minimum=6, maximum=22):
    words = [rng.choice(WORDS) for _ in range(rng.randint(minimum, maximum))]
    words[0] = words[0].capitalize()
    return " ".join(words) + "."


def note_text(rng, planted):
    parts = [sentence(rng) for _ in range(rng.randint(1, 4))]
    text = " ".join(parts)
    if planted:
        text = text + " " + planted
    return text


def emit_text(lines, level, tag, text):
    """NOTE/TEXT value, with CONT lines for line breaks and CONC splitting at 200 characters."""
    chunks = text.split("\n")
    first = True
    for chunk in chunks:
        pieces = [chunk[i:i + 200] for i in range(0, len(chunk), 200)] or [""]
        for n, piece in enumerate(pieces):
            if first:
                lines.append(f"{level} {tag} {piece}")
                first = False
            elif n == 0:
                lines.append(f"{level + 1} CONT {piece}")
            else:
                lines.append(f"{level + 1} CONC {piece}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("output")
    ap.add_argument("--people", type=int, default=110000)
    ap.add_argument("--seed", type=int, default=193)
    args = ap.parse_args()
    rng = random.Random(args.seed)

    n_people = args.people
    n_sources = max(20, round(n_people * 2140 / 112790))
    n_media = max(10, round(n_people * 7387 / 112790))
    n_shared_notes = max(20, round(n_people * 0.05))
    n_repos = 12

    counts = {"FH Bridge 2.4.0": 0, "Zebulon-Quartermain": 0, "census enumerator": 0, "Smith & Sons": 0}

    def planted(kind):
        r = rng.random()
        if kind == "inline" and r < 0.0004:
            counts["FH Bridge 2.4.0"] += 1
            return "Recorded with FH Bridge 2.4.0 during import."
        if r < 0.05:
            counts["census enumerator"] += 1
            return "The census enumerator wrote the surname differently."
        if r < 0.052:
            counts["Smith & Sons"] += 1
            return "Employed by Smith & Sons."
        return None

    L = []
    L += ["0 HEAD", "1 SOUR FHBridgeLargeSample", "2 NAME Synthetic large sample for findText", "1 GEDC", "2 VERS 5.5.1",
          "2 FORM LINEAGE-LINKED", "1 CHAR UTF-8", "1 SUBM @U1@", "0 @U1@ SUBM", "1 NAME Large Sample Generator"]

    for r in range(1, n_repos + 1):
        L += [f"0 @R{r}@ REPO", f"1 NAME Synthetic Record Office {r}"]

    for s in range(1, n_sources + 1):
        title = f"Parish register volume {s}"
        if rng.random() < 0.01:
            title += " Zebulon-Quartermain collection"
            counts["Zebulon-Quartermain"] += 1
        L += [f"0 @S{s}@ SOUR", f"1 TITL {title}", f"1 AUTH Registrar {rng.choice(SURNAMES)}", f"1 REPO @R{rng.randint(1, n_repos)}@"]
        if rng.random() < 0.3:
            emit_text(L, 1, "NOTE", note_text(rng, None))

    for m in range(1, n_media + 1):
        L += [f"0 @M{m}@ OBJE", "1 FILE sample.jpg", "2 FORM jpg", f"2 TITL Photograph {m}"]

    shared_with_phrase = 0
    for n in range(1, n_shared_notes + 1):
        phrase = None
        if rng.random() < 0.002:
            phrase = "Imported by FH Bridge 2.4.0."
            counts["FH Bridge 2.4.0"] += 1
            shared_with_phrase += 1
        elif rng.random() < 0.1:
            phrase = "The census enumerator also listed the lodgers."
            counts["census enumerator"] += 1
        text = note_text(rng, phrase) + "\n" + sentence(rng)
        emit_text(L, 0, f"@N{n}@ NOTE", text)

    def citation(level):
        out = [f"{level} SOUR @S{rng.randint(1, n_sources)}@", f"{level + 1} PAGE Page {rng.randint(1, 600)}"]
        if rng.random() < 0.25:
            text = sentence(rng, 8, 30)
            if rng.random() < 0.01:
                text += " Zebulon-Quartermain."
                counts["Zebulon-Quartermain"] += 1
            out.append(f"{level + 1} DATA")
            emit_text(out, level + 2, "TEXT", text)
        if rng.random() < 0.15:
            ph = planted("cite")
            emit_text(out, level + 1, "NOTE", note_text(rng, ph))
        return out

    def fact(level, tag, with_value, year=None):
        if year is None:
            year = rng.randint(1780, 1960)
        out = [f"{level} {tag}" + (f" {rng.choice(OCCUPATIONS)}" if tag == "OCCU" else ""),
               f"{level + 1} DATE {rng.randint(1, 28)} {rng.choice('JAN FEB MAR APR MAY JUN JUL AUG SEP OCT NOV DEC'.split())} {year}",
               f"{level + 1} PLAC {rng.choice(PLACES)}"]
        if rng.random() < 0.35:
            out += citation(level + 1)
        if rng.random() < 0.25:
            emit_text(out, level + 1, "NOTE", note_text(rng, planted("inline")))
        elif rng.random() < 0.05:
            out.append(f"{level + 1} NOTE @N{rng.randint(1, n_shared_notes)}@")
        return out

    # Four generations in id bands. Couples come from one band (husband male, wife female) and
    # their children from the next band, so ancestor/descendant searches have depth, roles match
    # sex, and a child is born about 30 years after the parents.
    BANDS = [0.15, 0.30, 0.30, 0.25]
    edges = [0]
    for share in BANDS:
        edges.append(edges[-1] + round(n_people * share))
    edges[-1] = n_people
    band_of = {}
    for k in range(4):
        for i in range(edges[k] + 1, edges[k + 1] + 1):
            band_of[i] = k
    sex_of = {i: ("M" if rng.random() < 0.5 else "F") for i in range(1, n_people + 1)}
    birth_year = {i: 1790 + 32 * band_of[i] + rng.randint(-6, 6) for i in range(1, n_people + 1)}

    people_fams = {i: [] for i in range(1, n_people + 1)}
    people_famc = {}
    fam_records = []
    for k in range(3):
        males = [i for i in range(edges[k] + 1, edges[k + 1] + 1) if sex_of[i] == "M"]
        females = [i for i in range(edges[k] + 1, edges[k + 1] + 1) if sex_of[i] == "F"]
        rng.shuffle(males)
        rng.shuffle(females)
        kids = list(range(edges[k + 1] + 1, edges[k + 2] + 1))
        cursor = 0
        pair = 0
        while cursor < len(kids):
            husb = males[pair % len(males)] if rng.random() > 0.15 else rng.choice(males)
            wife = females[pair % len(females)] if rng.random() > 0.15 else rng.choice(females)
            pair += 1
            fam_id = len(fam_records) + 1
            children = kids[cursor:cursor + rng.choice([0, 1, 1, 2, 2, 3, 4])]
            cursor += len(children)
            for c in children:
                people_famc[c] = fam_id
            people_fams[husb].append(fam_id)
            people_fams[wife].append(fam_id)
            fam_records.append((fam_id, husb, wife, children))
    n_fams = len(fam_records)

    living_flagged = 0
    private_flagged = 0
    for i in range(1, n_people + 1):
        sex = sex_of[i]
        band = band_of[i]
        by = birth_year[i]
        is_living = band >= 2 and rng.random() < (0.06 if band == 2 else 0.18)
        is_private = rng.random() < 0.03
        given = rng.choice(FIRST_M if sex == "M" else FIRST_F)
        L += [f"0 @I{i}@ INDI", f"1 NAME {given} /{rng.choice(SURNAMES)}/", f"1 SEX {sex}"]
        L += fact(1, "BIRT", False, by)
        if not is_living and rng.random() < (1.0 if band < 2 else 0.9 if band == 2 else 0.6):
            L += fact(1, "DEAT", False, by + rng.randint(25, 90))
        for tag, with_value in rng.sample(FACTS, rng.randint(0, 3)):
            L += fact(1, tag, with_value, by + rng.randint(5, 60))
        if rng.random() < 0.06:
            emit_text(L, 1, "NOTE", note_text(rng, planted("inline")))
        if rng.random() < 0.02:
            L.append(f"1 NOTE @N{rng.randint(1, n_shared_notes)}@")
        if rng.random() < 0.06:
            L.append(f"1 OBJE @M{rng.randint(1, n_media)}@")
        if is_living or is_private:
            L.append("1 _FLGS")
            if is_living:
                L.append("2 __LIVING")
                living_flagged += 1
            if is_private:
                L.append("2 __PRIVATE")
                private_flagged += 1
        if i in people_famc:
            L.append(f"1 FAMC @F{people_famc[i]}@")
        for f in people_fams[i]:
            L.append(f"1 FAMS @F{f}@")

    for f, husb, wife, kids in fam_records:
        L += [f"0 @F{f}@ FAM", f"1 HUSB @I{husb}@", f"1 WIFE @I{wife}@"]
        for k in kids:
            L.append(f"1 CHIL @I{k}@")
        if rng.random() < 0.8:
            L += fact(1, "MARR", False, max(birth_year[husb], birth_year[wife]) + rng.randint(18, 30))

    L.append("0 TRLR")
    with open(args.output, "w", encoding="utf-8", newline="\r\n") as fh:
        fh.write("\n".join(L) + "\n")

    manifest = {
        "file": args.output.split("/")[-1],
        "seed": args.seed,
        "individuals": n_people, "families": n_fams, "sources": n_sources, "media": n_media,
        "sharedNotes": n_shared_notes, "lines": len(L),
        "generations": 4, "livingFlagged": living_flagged, "privateFlagged": private_flagged,
        "plantedPhraseOccurrences": counts,
        "note": "'FH Bridge 2.4.0' and 'Zebulon-Quartermain' are the exact number of texts a findText for the "
                "phrase should hit (each shared note, event note, citation note, transcription or source title "
                "counts once). 'census enumerator' and 'Smith & Sons' are counts of planted texts; the random "
                "word list never produces those phrases by chance.",
    }
    with open(args.output + ".manifest.json", "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2)
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
