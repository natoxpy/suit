LibreOffice (headless): convert and inspect office documents.
- Convert: `soffice --headless --convert-to pdf --outdir /scratch/<id> file.docx` (also docx, odt, xlsx, csv, txt...). Use --outdir: the project may be read-only.
- Read the text of a document: convert it to txt, then read that file.
- Headless only: there is no screen. One soffice at a time (a second one waits for the first).
