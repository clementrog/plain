#if canImport(UIKit)
import UIKit

extension PlainPhoneEditor {
    package func noteSpot() -> NotePlace? {
        guard isEditable, !hasMarkedText(), !isYAML else { return nil }
        content.restyleNow()
        return NoteEdit.place(selection:selectedRange,text:source as NSString,notes:content.notes,
            codeBlocks:content.codeBlocks,tables:content.tables,styles:content.styles,body:content.body)
    }
    public var canAddNote: Bool { noteSpot() != nil }
    public func addNote() {
        guard let place=noteSpot() else { return }
        presentNote(nil,place:place)
    }
    public static func withoutNotes(in source:String) -> String? { NoteEdit.withoutNotes(in:source) }
    package func showNote(_ note:NoteShape) { presentNote(note,place:nil) }
    private func presentNote(_ note:NoteShape?,place:NotePlace?) {
        var responder:UIResponder?=self
        while responder != nil && !(responder is UIViewController) { responder=responder?.next }
        guard let host=responder as? UIViewController,host.presentedViewController == nil else { return }
        let selection=selectedRange, original=source
        let context=note?.lines.map { $0.count == 1 ? "Line \($0.lowerBound)" : "Lines \($0.lowerBound)–\($0.upperBound)" }
            ?? (source as NSString).substring(with:selection)
        let locked=noteEditIssue?(original) ?? (isEditable ? nil : readOnlyReason)
        let sheet=PhoneNoteSheet(text:note?.said ?? "",context:context,isEditingNote:note != nil,locked:locked)
        activeNote=note?.range.location;setNeedsDisplay()
        sheet.closed={ [weak self] in self?.activeNote=nil;self?.setNeedsDisplay() }
        sheet.commit={ [weak self] typed in
            let changed="The file changed. Copy your note and reopen it."
            guard let self,!self.isYAML,self.source.utf8.elementsEqual(original.utf8) else { return changed }
            if let issue=self.noteEditIssue?(original) { return issue }
            guard self.isEditable else { return self.readOnlyReason }
            let change:FormatEdit.Change
            if let typed {
                guard let text=NoteEdit.cleaned(typed) else { return typed.contains("--") ? "Remove the double hyphen from your note." : "Enter a note first." }
                if let note {
                    guard let replacement=NoteEdit.replacement(note,typed:text,selection:selection) else { return nil }
                    change=replacement
                } else if let place { change=NoteEdit.insertion(text,at:place,source:original as NSString,selection:selection) }
                else { return changed }
            } else if let note {
                let range=NoteEdit.removal(note,text:original as NSString)
                change=FormatEdit.Change(range:range,text:"",selection:NoteEdit.keeping(selection,around:range,becoming:0))
            } else { return changed }
            return self.apply(change) ? nil : changed
        }
        sheet.modalPresentationStyle = .pageSheet
        if let presentation=sheet.sheetPresentationController {
            presentation.detents=[.custom(identifier:.init("note")) { _ in 216 }]
            presentation.prefersGrabberVisible=true;presentation.preferredCornerRadius=34
        }
        host.present(sheet,animated:true)
    }

    /// Mark rectangles in the text view's coordinates, including revealed comments.
    package func noteMarks() -> [(note:NoteShape,rect:CGRect)] {
        guard content.isStyled,content.styles.count == textStorage.length else { return [] }
        let origin=CGPoint(x:textContainerInset.left,y:textContainerInset.top)
        return content.notes.compactMap { note in
            let index=note.marked?.location ?? note.range.location
            guard index < textStorage.length else { return nil }
            let glyph=editorLayout.glyphIndexForCharacter(at:index)
            let used=editorLayout.lineFragmentUsedRect(forGlyphAt:glyph,effectiveRange:nil)
            if note.block != nil {
                return (note,CGRect(x:bounds.width-20,y:used.minY+origin.y,width:18,height:Theme.lineHeight))
            }
            let box=editorLayout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:textContainer)
            return (note,CGRect(x:box.minX+origin.x,y:used.minY+origin.y,width:max(18,box.width),height:used.height))
        }
    }
    package func note(at point:CGPoint) -> NoteShape? {
        guard content.isStyled else { return nil }
        if let note=noteMarks().first(where:{ $0.rect.insetBy(dx:-5,dy:-5).contains(point) })?.note { return note }
        let local=CGPoint(x:point.x-textContainerInset.left,y:point.y-textContainerInset.top)
        let glyph=editorLayout.glyphIndex(for:local,in:textContainer)
        guard glyph < editorLayout.numberOfGlyphs,
              editorLayout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:textContainer).contains(local) else { return nil }
        let character=editorLayout.characterIndexForGlyph(at:glyph)
        return content.notes.first { NSLocationInRange(character,$0.range) }
    }
    package func drawNoteMark(over room:CGRect,lineTop:CGFloat) {
        let dark=traitCollection.userInterfaceStyle == .dark
        let body=CGRect(x:room.minX+2.5,y:lineTop+Theme.baseline-Theme.mono.capHeight/2-6,width:13,height:10)
        let bubble=UIBezierPath(roundedRect:body,cornerRadius:3)
        // The tail turns the same way as the body: the other way, the strip they share is left unpainted.
        bubble.move(to:CGPoint(x:body.minX+3,y:body.maxY-0.5))
        bubble.addLine(to:CGPoint(x:body.minX+7,y:body.maxY-0.5))
        bubble.addLine(to:CGPoint(x:body.minX+3,y:body.maxY+3));bubble.close()
        (dark ? UIColor(red:0.98,green:0.76,blue:0.28,alpha:0.55) : UIColor(red:0.96,green:0.68,blue:0.10,alpha:0.50)).setFill();bubble.fill()
        (dark ? UIColor(white:0.10,alpha:0.55) : UIColor(white:1,alpha:0.85)).setFill()
        UIRectFill(CGRect(x:body.minX+3,y:body.minY+3,width:7,height:1))
        UIRectFill(CGRect(x:body.minX+3,y:body.minY+6,width:5,height:1))
    }
    package func drawBlockNotes() {
        for (note,rect) in noteMarks() where note.block != nil {
            drawNoteMark(over:rect,lineTop:rect.minY)
            guard !note.isOnWholeBlock || activeNote == note.range.location,let marked=note.marked else { continue }
            let text=source as NSString
            let dark=traitCollection.userInterfaceStyle == .dark
            (dark ? UIColor(red:0.94,green:0.71,blue:0.33,alpha:0.85) : UIColor(red:0.89,green:0.64,blue:0.23,alpha:0.90)).setFill()
            var at=marked.location
            while at < NSMaxRange(marked) {
                var start=0,end=0,contentsEnd=0
                text.getLineStart(&start,end:&end,contentsEnd:&contentsEnd,for:NSRange(location:at,length:0))
                defer { at=max(end,at+1) }
                let line=text.substring(with:NSRange(start..<contentsEnd))
                if Style(rawValue:content.styles[start]).contains(.fence) || (note.onTable && line.allSatisfy { " \t|:->".contains($0) }) { continue }
                func draw(_ piece:NSRange) {
                    var first=piece.location,last=NSMaxRange(piece)
                    func skip(_ index:Int)->Bool {
                        let style=Style(rawValue:content.styles[index])
                        return [9,32,124].contains(text.character(at:index)) || style.contains(.quoteMark) || (style.isHidden && !typesetting.shows(index,style))
                    }
                    while first < last,skip(first) { first += 1 }
                    while last > first,skip(last-1) { last -= 1 }
                    guard first < last else { return }
                    let glyphs=editorLayout.glyphRange(forCharacterRange:NSRange(first..<last),actualCharacterRange:nil)
                    editorLayout.enumerateLineFragments(forGlyphRange:glyphs) { _,used,_,range,_ in
                        let part=NSIntersectionRange(range,glyphs)
                        guard part.length > 0 else { return }
                        let box=self.editorLayout.boundingRect(forGlyphRange:part,in:self.textContainer)
                        let y=min(used.minY+Theme.baseline+3,used.maxY-1.5)
                        UIRectFill(CGRect(x:box.minX+self.textContainerInset.left,y:(y+self.textContainerInset.top).rounded(),width:box.width,height:1.5))
                    }
                }
                var cell=start
                if note.onTable {
                    for index in start..<contentsEnd where text.character(at:index) == 124 && (index == start || text.character(at:index-1) != 92) {
                        draw(NSRange(cell..<index));cell=index+1
                    }
                }
                draw(NSRange(cell..<contentsEnd))
            }
        }
    }
}

@MainActor
private final class PhoneNoteSheet:UIViewController,UITextFieldDelegate {
    let input=UITextField()
    /// Nil input deletes the note. Nil result means the edit succeeded.
    var commit:((String?)->String?)!
    var closed:(()->Void)?
    private let initial:String,context:String,isEditingNote:Bool,locked:String?
    private let label=UILabel(),copy=UIButton(type:.system)
    init(text:String,context:String,isEditingNote:Bool,locked:String?) { initial=text;self.context=context;self.isEditingNote=isEditingNote;self.locked=locked;super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError("Use init") }
    override func viewDidLoad() {
        super.viewDidLoad();view.backgroundColor = .textBackgroundColor
        let cancel=UIButton(type:.system);cancel.setTitle("Cancel",for:.normal);cancel.titleLabel?.font = .systemFont(ofSize:16,weight:.medium);cancel.tintColor = .label
        cancel.addAction(UIAction { [weak self] _ in self?.dismiss(animated:true) },for:.touchUpInside)
        let title=UILabel();title.text="Note";title.font = .systemFont(ofSize:20,weight:.bold);title.textAlignment = .center
        let add=UIButton(type:.system);add.setTitle(isEditingNote ? "Done" : "Add",for:.normal);add.titleLabel?.font = .systemFont(ofSize:17,weight:.bold);add.tintColor = .label
        add.addAction(UIAction { [weak self] _ in self?.finish() },for:.touchUpInside)
        copy.setTitle("Copy",for:.normal)
        copy.addAction(UIAction { [weak self] _ in UIPasteboard.general.string=self?.input.text },for:.touchUpInside)
        let row=UIStackView(arrangedSubviews:[cancel,title,add]);row.distribution = .equalCentering
        label.text=locked ?? context;label.font = .systemFont(ofSize:15);label.textColor = .secondaryLabel;label.numberOfLines=2
        input.text=initial;input.placeholder="Note for the agent";input.font = .systemFont(ofSize:17);input.delegate=self
        input.accessibilityIdentifier="note-input";input.returnKeyType = .done;input.autocorrectionType = .no;input.smartDashesType = .no;input.smartQuotesType = .no
        let field=UIStackView();field.spacing=12
        if locked != nil {
            cancel.setTitle("Close",for:.normal);add.isHidden=true
            let note=UITextView();note.text=initial;note.isEditable=false;note.font=input.font;note.backgroundColor = .clear
            note.accessibilityIdentifier="note-preview";field.addArrangedSubview(note)
        } else { field.addArrangedSubview(input) }
        if locked == nil && isEditingNote {
            let trash=UIButton(type:.system);trash.setImage(UIImage(systemName:"trash"),for:.normal);trash.tintColor = .secondaryLabel;trash.accessibilityLabel="Delete Note"
            trash.widthAnchor.constraint(equalToConstant:44).isActive=true;trash.heightAnchor.constraint(equalToConstant:44).isActive=true
            trash.addAction(UIAction { [weak self] _ in self?.finish(delete:true) },for:.touchUpInside);field.addArrangedSubview(trash)
        }
        field.addArrangedSubview(copy);copy.isHidden=locked == nil
        copy.setContentCompressionResistancePriority(.required,for:.horizontal)
        for child in [row,label,field] { child.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(child) }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:20),row.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20),row.topAnchor.constraint(equalTo:view.topAnchor,constant:19),row.heightAnchor.constraint(equalToConstant:46),
            label.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:20),label.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20),label.topAnchor.constraint(equalTo:view.topAnchor,constant:71),label.heightAnchor.constraint(equalToConstant:40),
            field.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:20),field.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20),field.topAnchor.constraint(equalTo:view.topAnchor,constant:114),field.heightAnchor.constraint(equalToConstant:locked == nil ? 44 : 80)
        ])
    }
    override func viewDidAppear(_ animated:Bool) { super.viewDidAppear(animated);if locked == nil { input.becomeFirstResponder() } }
    override func viewDidDisappear(_ animated:Bool) { super.viewDidDisappear(animated);closed?() }
    private func finish(delete:Bool=false) {
        guard locked == nil else { return }
        if let message=commit(delete ? nil : (input.text ?? "")) {
            isModalInPresentation=true;label.text=message;label.textColor = .label;copy.isHidden=false
            UIAccessibility.post(notification:.announcement,argument:message)
        } else { dismiss(animated:true) }
    }
    func textFieldShouldReturn(_ textField:UITextField)->Bool { finish();return false }
}
#endif
