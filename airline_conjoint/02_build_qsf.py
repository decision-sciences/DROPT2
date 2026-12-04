"""
Build an importable Qualtrics survey (.qsf) from design_long.csv.

Structure:
    Block 1  Intro       instructions + travel-purpose segmentation question
    Block 2  Choice      12 choice tasks, each an HTML attribute table with
                         4 radio buttons (Option A / B / C / None)

Output: airline_conjoint.qsf
"""

import json
import pandas as pd

design = pd.read_csv("design_long.csv")

ROWS = [
    ("Airline",      "airline"),
    ("Price",        "price"),
    ("Stops",        "stops"),
    ("Departure",    "departure"),
    ("Seat pitch",   "pitch"),
    ("Checked bag",  "baggage"),
]

SID = "SV_airlineConjoint"
UID = "UR_airlineConjoint"


def table_html(task_df):
    """Render one choice task as a styled HTML table."""
    th = ('style="padding:8px 12px;border:1px solid #ccc;background:#f2f2f2;'
          'text-align:center;font-weight:bold;"')
    td = 'style="padding:8px 12px;border:1px solid #ccc;text-align:center;"'
    lb = ('style="padding:8px 12px;border:1px solid #ccc;background:#fafafa;'
          'text-align:left;font-weight:bold;"')

    h = ['<table style="border-collapse:collapse;width:100%;max-width:640px;'
         'font-size:15px;margin-bottom:14px;">']
    h.append(f'<tr><td {lb}></td>'
             + "".join(f'<td {th}>Option {c}</td>' for c in "ABC") + "</tr>")
    for label, col in ROWS:
        cells = "".join(f'<td {td}>{v}</td>' for v in task_df[col])
        h.append(f'<tr><td {lb}>{label}</td>{cells}</tr>')
    h.append("</table>")
    return "".join(h)


def mc_question(qid, tag, text, choices, force=True):
    return {
        "SurveyID": SID,
        "Element": "SQ",
        "PrimaryAttribute": qid,
        "SecondaryAttribute": text[:100],
        "TertiaryAttribute": None,
        "Payload": {
            "QuestionText": text,
            "QuestionText_Unsafe": text,
            "DataExportTag": tag,
            "QuestionType": "MC",
            "Selector": "SAVR",
            "SubSelector": "TX",
            "Configuration": {"QuestionDescriptionOption": "UseText"},
            "QuestionDescription": text[:100],
            "Choices": {str(i + 1): {"Display": c} for i, c in enumerate(choices)},
            "ChoiceOrder": [str(i + 1) for i in range(len(choices))],
            "Validation": {"Settings": {
                "ForceResponse": "ON" if force else "OFF",
                "ForceResponseType": "ON" if force else "OFF",
                "Type": "None"}},
            "GradingData": [],
            "Language": [],
            "NextChoiceId": len(choices) + 1,
            "NextAnswerId": 1,
            "QuestionID": qid,
            "DefaultChoices": False,
        },
    }


def text_question(qid, tag, text):
    return {
        "SurveyID": SID,
        "Element": "SQ",
        "PrimaryAttribute": qid,
        "SecondaryAttribute": text[:100],
        "TertiaryAttribute": None,
        "Payload": {
            "QuestionText": text,
            "QuestionText_Unsafe": text,
            "DataExportTag": tag,
            "QuestionType": "DB",
            "Selector": "TB",
            "Configuration": {"QuestionDescriptionOption": "UseText"},
            "QuestionDescription": text[:100],
            "Validation": {"Settings": {"Type": "None"}},
            "GradingData": [],
            "Language": [],
            "NextChoiceId": 1,
            "NextAnswerId": 1,
            "QuestionID": qid,
        },
    }


# ----------------------------------------------------------------------
# Questions
# ----------------------------------------------------------------------
elements = []
intro_ids, task_ids = [], []

INTRO = (
    "<h3>Choosing a flight</h3>"
    "<p>On the next pages you will see <strong>12 sets of three flight "
    "options</strong>. Every set describes a round trip on the same route, "
    "on dates that work for you.</p>"
    "<p>The flights differ only on the features shown. Assume they are "
    "identical in every other respect.</p>"
    "<p>For each set, please pick the flight you would actually book. If you "
    "would not book any of the three, choose <em>None of these</em>.</p>"
    "<p>There are no right answers &mdash; we are only interested in your "
    "preferences.</p>"
)
elements.append(text_question("QID1", "Intro", INTRO))
intro_ids.append("QID1")

elements.append(mc_question(
    "QID2", "Purpose",
    "<p>Thinking about air travel over the past year, most of your trips were:</p>",
    ["Mostly for business", "Mostly for personal or leisure travel",
     "About an even mix", "I have not flown in the past year"]))
intro_ids.append("QID2")

CHOICES = ["Option A", "Option B", "Option C",
           "None of these &mdash; I would not book any of them"]

for t in sorted(design["task"].unique()):
    sub = design[design["task"] == t].sort_values("alt")
    qid = f"QID{100 + t}"
    text = (f"<p><strong>Set {t} of 12.</strong> Which of these flights would "
            f"you book?</p>" + table_html(sub))
    elements.append(mc_question(qid, f"T{t}", text, CHOICES))
    task_ids.append(qid)


def block_elements(qids):
    out = []
    for q in qids:
        out.append({"Type": "Question", "QuestionID": q})
        out.append({"Type": "Page Break"})
    return out[:-1]


blocks = [
    {"Type": "Default", "SubType": "", "Description": "Introduction",
     "ID": "BL_intro", "BlockElements": block_elements(intro_ids),
     "Options": {"BlockLocking": "false", "RandomizeQuestions": "false",
                 "BlockVisibility": "Expanded"}},
    {"Type": "Standard", "SubType": "", "Description": "Choice Tasks",
     "ID": "BL_tasks", "BlockElements": block_elements(task_ids),
     "Options": {"BlockLocking": "false", "RandomizeQuestions": "false",
                 "BlockVisibility": "Expanded"}},
]

survey = {
    "SurveyEntry": {
        "SurveyID": SID,
        "SurveyName": "Airline Ticket Conjoint (12 tasks, 3 alts + none)",
        "SurveyDescription": None,
        "SurveyOwnerID": UID,
        "SurveyBrandID": "brand",
        "DivisionID": None,
        "SurveyLanguage": "EN",
        "SurveyActiveResponseSet": "RS_default",
        "SurveyStatus": "Inactive",
        "SurveyStartDate": "0000-00-00 00:00:00",
        "SurveyExpirationDate": "0000-00-00 00:00:00",
        "SurveyCreationDate": "2026-08-26 00:00:00",
        "CreatorID": UID,
        "LastModified": "2026-08-26 00:00:00",
        "LastAccessed": "0000-00-00 00:00:00",
        "LastActivated": "0000-00-00 00:00:00",
        "Deleted": None,
    },
    "SurveyElements": [
        {"SurveyID": SID, "Element": "BL", "PrimaryAttribute": "Survey Blocks",
         "SecondaryAttribute": None, "TertiaryAttribute": None, "Payload": blocks},
        {"SurveyID": SID, "Element": "FL", "PrimaryAttribute": "Survey Flow",
         "SecondaryAttribute": None, "TertiaryAttribute": None,
         "Payload": {"Type": "Root", "FlowID": "FL_1", "Properties": {"Count": 3},
                     "Flow": [
                         {"Type": "Block", "ID": "BL_intro", "FlowID": "FL_2", "Autofill": []},
                         {"Type": "Block", "ID": "BL_tasks", "FlowID": "FL_3", "Autofill": []},
                     ]}},
        {"SurveyID": SID, "Element": "SO", "PrimaryAttribute": "Survey Options",
         "SecondaryAttribute": None, "TertiaryAttribute": None,
         "Payload": {
             "BackButton": "true", "SaveAndContinue": "true",
             "SurveyProtection": "PublicSurvey", "BallotBoxStuffingPrevention": "false",
             "NoIndex": "Yes", "SecureResponseFiles": "true",
             "SurveyExpiration": "None", "SurveyTermination": "DefaultMessage",
             "Header": "", "Footer": "", "ProgressBarDisplay": "VerboseText",
             "PartialData": "+1 week", "ValidationMessage": None,
             "PreviousButton": " &larr; ", "NextButton": " &rarr; ",
             "SurveyTitle": "Airline Ticket Conjoint",
             "SkinLibrary": "qualtrics", "SkinType": "templated",
             "Skin": {"brandingId": None, "templateId": "*base",
                      "overrides": None, "globalCustomStyles": {}},
             "NewScoring": 1, "EmailThankYou": "false", "ThankYouEmailMessageLibrary": None,
             "InactiveSurvey": "DefaultMessage", "PartialDeletion": None,
             "AnonymizeResponse": "No", "RecaptchaV3": "false",
             "SurveyMetaDescription": "Airline ticket conjoint",
         }},
        {"SurveyID": SID, "Element": "QC", "PrimaryAttribute": "Survey Question Count",
         "SecondaryAttribute": str(len(intro_ids) + len(task_ids)),
         "TertiaryAttribute": None, "Payload": None},
        *elements,
    ],
}

with open("airline_conjoint.qsf", "w") as f:
    json.dump(survey, f, indent=1)

# sanity check
back = json.load(open("airline_conjoint.qsf"))
print(f"QSF valid JSON. Elements: {len(back['SurveyElements'])}, "
      f"questions: {sum(1 for e in back['SurveyElements'] if e['Element'] == 'SQ')}")
print("Wrote airline_conjoint.qsf")
