# guided4 and heldout4: the final blind sets for typed Ask (frozen Dec 16)

Written by six fresh Claude Sonnet helpers, each reading only its brief and the files beside it (the 36 types,
the synthetic world's facts, and for guided4 the figure keys and the labeling rules drawn from the owner's guided3
review). No helper saw code, earlier sets, results or reports. Sonnet was chosen so the test writers differ from the
Opus helpers who wrote the classifier's training templates.

- **guided4a/b/c.json** (630): per writer 5 questions for each of the 36 types and 30 close but unsupported ones.
  Style leans: a everyday and quick, b wordy and roundabout, c precise and specific. Labels are the writers'; they
  get AI labelers and the owner's review before the run. `expected` filled by `ask-eval expect`.
- **heldout4-questions.json** (330): general questions written without the type list, by three people (h4a a renter
  curbing food and shopping, h4b saving for a house, h4c English as a second language). Unlabelled; labels come next,
  then review. It measures how much of what people really ask typed Ask answers.

Sessions A and B (features, classifier coverage) never see these. One run, after A and B are merged, on the owner's okay.
