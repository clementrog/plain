#if canImport(UIKit)
import UIKit

package typealias EditorTextView = PlainPhoneEditor

/// TextKit 1 editor. Its storage is the original Markdown, never a rendered substitute.
public final class PlainPhoneEditor: UITextView, UITextViewDelegate {
    package var activeNote: Int?
    package let content: TextContent
    package let typesetting: Typesetting
    package let editorLayout: EditorLayoutManager
    private var pendingLink:(destination:String,generation:Int)?
    private var applyingEdits=false
    private var observedSelectionGestures=Set<ObjectIdentifier>()
    private var selectingGestures=Set<ObjectIdentifier>()
    private var armed = false
    private var shownInlines:[NSRange]=[]
    private var calmWork:DispatchWorkItem?
    private var calmSelection:NSRange?

    private let tapDelegate=PhoneTapDelegate()
    private var previousSize: CGSize = .zero
    public var readOnlyReason="Read-only: file not yet verified"
    /// Ask the host too. A refresh can reach its document before it reaches this view.
    public var noteEditIssue: ((String) -> String?)?
    public var onTextChange: (() -> Void)?
    public var onLink: ((String) -> Void)?
    public var onScroll: ((CGFloat) -> Void)?
    public var onStyleTiming:((Double)->Void)?
    package func didStyleText(_ milliseconds:Double) { onStyleTiming?(milliseconds) }
    public var onDisplay: (() -> Void)?
    public var onSelectionChange: ((Bool) -> Void)?
    public var onSelection: ((Int,Int) -> Void)?
    private var codeButtons:[UIButton]=[]
    private var phoneConflicts:[Conflict]=[]
    private var conflictViews:[(conflict:Conflict,view:UIStackView,height:CGFloat)]=[]
    private var conflictWidth:CGFloat=0
    private var decideConflict:((Int,Bool)->Void)?
    /// The pictures, drawings and movies of the text: the Mac's own embeds. See Diagrams.swift and PhoneEmbeds.swift.
    package lazy var diagrams=Diagrams(view:self)
    var embedViews:[PhoneEmbedView]=[]
    /// What the host found of the file an embed names, by its destination as written. Asked while
    /// the text is laid out: it answers at once, `.pending` for a file it has to fetch, and says
    /// `embedsChanged` when that file came.
    public var onEmbed:((String)->EmbedFile)? {
        get { diagrams.lookup }
        set { diagrams.lookup=newValue;embedsChanged() }
    }
    /// The action a block offers was tapped: see `EmbedFile.unavailable`.
    public var onEmbedAction:((String)->Void)?
    /// These files changed, or came: `onEmbed` is asked again for each. All of them with nil.
    public func embedsChanged(_ destinations:[String]?=nil) {
        if let destinations { diagrams.reload(Set(destinations)) } else { diagrams.reload() }
    }
    var embedText:TextContent? { content }
    var embedLayout:NSLayoutManager? { editorLayout }
    var embedContainer:NSTextContainer? { textContainer }
    var embedStorage:NSTextStorage? { textStorage }
    var embedOrigin:CGPoint { CGPoint(x:textContainerInset.left,y:textContainerInset.top) }
    /// The room some lines take changed: tables and the views over the text follow.
    package func embedsMoved() { editorLayout.phoneTables.invalidate();setNeedsLayout();setNeedsDisplay() }
    /// Runs a change of the room some lines take. The text at the top of the screen stays where it is.
    /// The text view moves with such a change by itself in some cases and not in others: where the
    /// top line ends up on the screen is measured, and only what is left is corrected.
    /// For a change of the text's own size, the text itself: the room above a heading changes with it.
    package func keepingTop(ofText:Bool=false,_ change:()->Void) {
        guard window != nil,textStorage.length > 0,bounds.height > 0 else { change();embedsMoved();return }
        updateTableSize()
        let top=contentOffset.y+adjustedContentInset.top-textContainerInset.top
        let glyph=editorLayout.glyphIndex(for:CGPoint(x:0,y:max(0,top)),in:textContainer)
        let character=editorLayout.characterIndexForGlyph(at:glyph)
        func onScreen() -> CGFloat {
            if ofText,let place=position(from:beginningOfDocument,offset:character) { return caretRect(for:place).minY-contentOffset.y }
            return editorLayout.lineFragmentRect(forGlyphAt:editorLayout.glyphIndexForCharacter(at:character),effectiveRange:nil).minY-contentOffset.y
        }
        let before=onScreen()
        change()
        embedsMoved()
        updateTableSize()
        layoutIfNeeded()
        guard character < textStorage.length else { return }
        var y=contentOffset.y+onScreen()-before
        if ofText {
            // Smaller text makes a shorter note: no blank past its end.
            editorLayout.ensureLayout(for:textContainer);updateTableSize()
            y=max(-adjustedContentInset.top,min(y,contentSize.height-bounds.height+adjustedContentInset.bottom))
        }
        if abs(y-contentOffset.y) > 0.5 { setContentOffset(CGPoint(x:contentOffset.x,y:y),animated:false) }
    }
    /// The address of a link at a character. Not inside an embed's own source: a tap there edits it.
    private func link(at character:Int) -> String? {
        content.diagrams.contains { NSLocationInRange(character,$0.range) } ? nil : content.link(at:character)
    }
    public override func touchesShouldCancel(in view:UIView) -> Bool {
        // A swipe that starts on a picture scrolls the note.
        view is PhoneEmbedView || super.touchesShouldCancel(in:view)
    }
    public override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        // A touch on a picture is the picture's: it places no caret and selects no text.
        if gesture.view === self,gesture !== panGestureRecognizer,embedViews.contains(where:{ $0.holds(gesture.location(in:$0)) }) { return false }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    #if DEBUG
    // Headless journeys read scroll/selection without changing touch handling.
    public override var accessibilityValue:String? {
        get {
            if ProcessInfo.processInfo.environment["PLAIN_TEST_SCROLL"] == "1" {
                return "scroll=\(contentOffset.y);selection=\(selectedRange.location),\(selectedRange.length)"
            }
            return super.accessibilityValue
        }
        set { super.accessibilityValue=newValue }
    }
    #endif

    public var topSourcePosition:Int {
        guard let position=closestPosition(to:CGPoint(x:textContainerInset.left,y:contentOffset.y+adjustedContentInset.top+textContainerInset.top)) else { return 0 }
        return offset(from:beginningOfDocument,to:position)
    }

    public var headings: [(level: Int, title: String, position: Int)] { content.styledHeadings().map { ($0.level,$0.title,$0.lineStart) } }
    public var source: String {
        get { content.snapshot() }
        set { content.load(newValue); undoManager?.removeAllActions(); setNeedsDisplay() }
    }
    public var isYAML: Bool {
        get { content.isYAML }
        set { content.isYAML=newValue; content.load(source) }
    }
    package var revealedLine: NSRange? { typesetting.revealed }
    package var lineWidth: CGFloat? { max(1,bounds.width-textContainerInset.left-textContainerInset.right-2*textContainer.lineFragmentPadding) }
    package var needsDisplay: Bool { get { false } set { if newValue { setNeedsDisplay() } } }
    package func hasMarkedText() -> Bool { markedTextRange != nil }
    package func headingsChanged() {}
    package func contentWillLoad() { editorLayout.phoneTables.reset();armed=false;typesetting.revealed=nil;typesetting.inlineMarkers=nil;typesetting.folded=[];typesetting.typedBox=nil }
    package func contentDidEdit(_ range: NSRange) { if armed { typesetting.revealed=(textStorage.string as NSString).paragraphRange(for:range);typesetting.inlineMarkers=nil } }

    public init(frame: CGRect = .zero) {
        let content=TextContent(), layout=EditorLayoutManager(), container=ColumnContainer(size:CGSize(width:max(frame.width,1),height:CGFloat.greatestFiniteMagnitude)), typesetting=Typesetting()
        self.content=content;self.typesetting=typesetting;self.editorLayout=layout
        layout.delegate=typesetting;layout.addTextContainer(container);content.storage.addLayoutManager(layout)
        container.content=content;container.widthTracksTextView=true;container.lineFragmentPadding=0
        super.init(frame:frame,textContainer:container)
        content.view=self;delegate=self
        textContainerInset=UIEdgeInsets(top:11,left:20,bottom:100,right:20)
        paint()
        Theme.use(traits:traitCollection)
        typingAttributes=Theme.base
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view:PlainPhoneEditor, _:UITraitCollection) in
            Theme.use(traits:view.traitCollection)
            view.textLooksChanged()
        }
        autocorrectionType = .no;spellCheckingType = .no;autocapitalizationType = .none
        inlinePredictionType = .no
        mathExpressionCompletionType = .no
        writingToolsBehavior = .none
        keyboardType = .asciiCapable
        smartQuotesType = .no;smartDashesType = .no;smartInsertDeleteType = .no
        isFindInteractionEnabled=true
        alwaysBounceVertical=true
        let tap=UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
        tap.cancelsTouchesInView=false;tapDelegate.editor=self;tap.delegate=tapDelegate
        addGestureRecognizer(tap)


    }
    /// The font or the size of the text changed: the same text, drawn again.
    func textLooksChanged() {
        let undo=undoManager,registered=undo?.isUndoRegistrationEnabled == true
        if registered { undo?.disableUndoRegistration() }
        content.faceChanged()
        if registered { undo?.enableUndoRegistration() }
        editorLayout.phoneTables.invalidate()
        setNeedsLayout()
    }
    /// What UIKit draws itself keeps the colour it was given: given again when the theme changes.
    private func paint() {
        backgroundColor=Theme.page;tintColor=Theme.tint
        for item in conflictViews { paint(item.view) }
    }
    private func paint(_ conflict:UIStackView) {
        conflict.backgroundColor=Theme.box
        for case let label as UILabel in conflict.arrangedSubviews { label.textColor=Theme.label }
    }
    /// Another theme: the same text where it is, only drawn again. Nothing is styled or laid out anew, as each
    /// colour in the text is looked up when it is drawn.
    func themeChanged() {
        paint()
        // UIKit draws the text in a view of its own in this one, beside the embeds.
        setNeedsDisplay();for view in subviews { view.setNeedsDisplay() }
        if inputAccessoryView != nil { inputAccessoryView=makeAccessory();reloadInputViews() }
    }
    public override func becomeFirstResponder() -> Bool {
        if isEditable,inputAccessoryView == nil { inputAccessoryView=makeAccessory() }
        return super.becomeFirstResponder()
    }
    private func makeAccessory() -> UIInputView {
        // Paper's row is part of the keyboard: 40 pt caps, 6 pt gutters, 5 pt side insets.
        let bar=UIInputView(frame:CGRect(x:0,y:0,width:bounds.width,height:52),inputViewStyle:.keyboard)
        bar.autoresizingMask = .flexibleWidth
        // The native keyboard's opaque palette keeps the accessory continuous with its surface.
        bar.backgroundColor=Theme.keyboard
        bar.layer.cornerRadius=29
        bar.layer.maskedCorners=[.layerMinXMinYCorner,.layerMaxXMinYCorner]
        bar.layer.cornerCurve = .continuous
        bar.clipsToBounds=false
        // Fill only the clear wedges outside the keyboard's lower top corners. These do not
        // cover its keys, and use public accessory-view drawing rather than keyboard internals.
        let radius:CGFloat=29
        for right in [false,true] {
            let patch=UIView(frame:CGRect(x:right ? bar.bounds.width-radius : 0,y:52,width:radius,height:radius))
            patch.isUserInteractionEnabled=false;patch.backgroundColor=bar.backgroundColor
            patch.autoresizingMask=right ? .flexibleLeftMargin : []
            let wedge=UIBezierPath()
            wedge.move(to:.zero);wedge.addLine(to:CGPoint(x:radius,y:0))
            wedge.addLine(to:CGPoint(x:radius,y:2))
            wedge.addArc(withCenter:CGPoint(x:radius,y:radius),radius:radius-2,startAngle:-.pi/2,endAngle:-.pi,clockwise:false)
            wedge.addLine(to:CGPoint(x:0,y:radius));wedge.close()
            if right { wedge.apply(CGAffineTransform(a:-1,b:0,c:0,d:1,tx:radius,ty:0)) }
            let mask=CAShapeLayer();mask.frame=patch.bounds;mask.path=wedge.cgPath;patch.layer.mask=mask
            bar.addSubview(patch)
        }
        let join=UIView(frame:CGRect(x:0,y:52,width:bar.bounds.width,height:2))
        join.backgroundColor=bar.backgroundColor;join.isUserInteractionEnabled=false;join.autoresizingMask = .flexibleWidth
        bar.addSubview(join)
        let row=UIStackView();row.axis = .horizontal;row.distribution = .fillEqually;row.spacing=6
        row.translatesAutoresizingMaskIntoConstraints=false;bar.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:bar.leadingAnchor,constant:5),
            row.trailingAnchor.constraint(equalTo:bar.trailingAnchor,constant:-5),
            row.topAnchor.constraint(equalTo:bar.topAnchor,constant:6),
            row.heightAnchor.constraint(equalToConstant:40)
        ])
        func button(_ title:String,_ symbol:String,_ action:@escaping ()->Void) -> UIButton {
            let key=UIButton(type:.system)
            let glyph=UIImageView(image:UIImage(systemName:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.regular)))
            glyph.contentMode = .scaleAspectFit;glyph.translatesAutoresizingMaskIntoConstraints=false
            key.addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.widthAnchor.constraint(equalToConstant:20),glyph.heightAnchor.constraint(equalToConstant:20),
                glyph.centerXAnchor.constraint(equalTo:key.centerXAnchor),glyph.centerYAnchor.constraint(equalTo:key.centerYAnchor)
            ])
            key.accessibilityLabel=title;key.tintColor = .label
            key.backgroundColor=Theme.key
            key.layer.cornerRadius=10
            key.addAction(UIAction { _ in action() },for:.touchUpInside)
            row.addArrangedSubview(key);return key
        }
        _=button("Indent","increase.indent") { [weak self] in self?.indent(out:false) }
        _=button("Outdent","decrease.indent") { [weak self] in self?.indent(out:true) }
        _=button("Task","checklist") { [weak self] in self?.insertTask() }
        let heading=button("Heading","number") {}
        heading.menu=UIMenu(children:[("Heading 1",FormatEdit.Command.heading1),("Heading 2",.heading2),("Heading 3",.heading3),("Body",.body)].map { title,command in UIAction(title:title) { [weak self] _ in self?.run(command) } })
        heading.showsMenuAsPrimaryAction=true
        _=button("Code block","chevron.left.forwardslash.chevron.right") { [weak self] in self?.run(.codeBlock) }
        _=button("Table","tablecells") { [weak self] in self?.insertTable() }
        _=button("Hide keyboard","keyboard.chevron.compact.down") { [weak self] in self?.resignFirstResponder() }
        return bar
    }
    public required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    public override func layoutSubviews() {
        super.layoutSubviews()
        observeSelectionGestures()
        let resized=bounds.size != previousSize
        if bounds.width != previousSize.width { content.alignTables() }
        previousSize=bounds.size
        updateTableSize()
        // Follow a table caret when the keyboard changes the viewport, not on each pan frame.
        if resized,isFirstResponder { revealTableCaret() }
        layoutCodeButtons()
        layoutConflictViews()
        layoutEmbedViews()
    }
    public func textViewDidChange(_ textView: UITextView) { armed=true;if markedTextRange == nil { content.restyleNow();updateReveal(immediate:true) };revealTableCaret();if !applyingEdits { onTextChange?() } }
    public func textViewDidChangeSelection(_ textView: UITextView) { if isFirstResponder { armed=true };updateSelectionBar();updateReveal();revealTableCaret();onSelection?(selectedRange.location,topSourcePosition) }
    private func updateSelectionBar() {
        let selected=selectedRange.length > 0
        onSelectionChange?(selected)
    }
    public func textView(_ textView:UITextView, editMenuForTextIn range:NSRange, suggestedActions:[UIMenuElement]) -> UIMenu? {
        guard isEditable else {
            return UIMenu(children:[UIAction(title:readOnlyReason,attributes:.disabled) { _ in }] + suggestedActions)
        }
        guard !isYAML else { return UIMenu(children:suggestedActions) }
        var actions:[UIMenuElement]=[
            UIAction(title:"Bold",image:UIImage(systemName:"bold")) { [weak self] _ in self?.bold() },
            UIAction(title:"Italic",image:UIImage(systemName:"italic")) { [weak self] _ in self?.italic() },
            UIAction(title:"Link",image:UIImage(systemName:"link")) { [weak self] _ in self?.makeLink() }
        ]
        if canAddNote { actions.append(UIAction(title:"Add Note",image:UIImage(systemName:"text.bubble")) { [weak self] _ in self?.addNote() }) }
        actions.append(UIAction(title:"Strikethrough",image:UIImage(systemName:"strikethrough")) { [weak self] _ in self?.strikethrough() })
        return UIMenu(children:[UIMenu(options:.displayInline,children:actions)] + suggestedActions)
    }

    public func textViewDidEndEditing(_ textView:UITextView) { armed=false;updateReveal(immediate:true) }
    public func scrollViewDidScroll(_ scrollView: UIScrollView) { onScroll?(contentOffset.y) }
    public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        armed=true
        guard markedTextRange == nil, !content.isYAML, text == "\n" else { return true }
        content.restyleNow()
        if let change=ReturnEdit.change(selection:range,text:source as NSString,styles:content.styles,codeBlocks:content.codeBlocks,tables:content.tables,body:content.body) { apply(change);return false }
        return true
    }
    package func updateReveal(immediate:Bool=false) {
        guard immediate || selectingGestures.isEmpty else { return }
        let old=typesetting.revealed
        var line: NSRange?
        if armed {
            let text=source as NSString
            let selection=selectedRange
            var start=0,end=0,contentsEnd=0
            text.getParagraphStart(&start,end:&end,contentsEnd:&contentsEnd,for:NSRange(location:min(selection.location,text.length),length:0))
            if NSMaxRange(selection) <= contentsEnd { line=NSRange(location:start,length:end-start) }
        }
        typesetting.revealed=line
        let wanted=line.flatMap { content.revealedInlines(on:$0,for:selectedRange) }
        var inlines=wanted
        // The source of an embed shows whole and at once: its rows change once.
        let embed=line.map { line in content.diagrams.contains { NSIntersectionRange($0.range,line).length > 0 } } ?? false
        if !immediate,!embed,let wanted {
            let kept=old == line ? wanted.filter { shownInlines.contains($0.range) } : []
            if kept.count < wanted.count {
                inlines=kept
                if calmSelection != selectedRange || calmWork == nil {
                    calmWork?.cancel();calmSelection=selectedRange
                    let work=DispatchWorkItem { [weak self] in self?.calmWork=nil;self?.updateReveal(immediate:true) }
                    calmWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)
                }
            }
        } else { calmWork?.cancel();calmWork=nil;calmSelection=nil }
        shownInlines=inlines?.map(\.range) ?? []
        typesetting.inlineMarkers=inlines.map { $0.flatMap(\.markers) }
        typesetting.folded=inlines?.compactMap(\.folded) ?? []
        typesetting.typedBox=line.flatMap { Typesetting.typedBox(on:$0,selection:selectedRange,in:textStorage) }
        for range in [old,line].compactMap({$0}) where NSMaxRange(range) <= textStorage.length {
            editorLayout.invalidateGlyphs(forCharacterRange:range,changeInLength:0,actualCharacterRange:nil)
            editorLayout.invalidateLayout(forCharacterRange:range,actualCharacterRange:nil)
        }
        if old != line { content.revealChanged(from:old,to:line) }
        editorLayout.phoneTables.invalidate()
        setNeedsLayout()
        setNeedsDisplay()
    }
    private func observeSelectionGestures() {
        var gestures=gestureRecognizers ?? []
        for interaction in interactions.compactMap({ $0 as? UITextInteraction }) { gestures += interaction.gesturesForFailureRequirements }
        for gesture in gestures where gesture !== panGestureRecognizer && (gesture is UILongPressGestureRecognizer || gesture is UIPanGestureRecognizer) {
            if observedSelectionGestures.insert(ObjectIdentifier(gesture)).inserted { gesture.addTarget(self,action:#selector(selectionGestureChanged(_:))) }
        }
    }
    @objc private func selectionGestureChanged(_ gesture:UIGestureRecognizer) {
        let key=ObjectIdentifier(gesture)
        switch gesture.state {
        case .began,.changed: selectingGestures.insert(key);calmWork?.cancel();calmWork=nil
        case .ended,.cancelled,.failed: selectingGestures.remove(key);if selectingGestures.isEmpty { updateReveal() }
        default: break
        }
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        defer { pendingLink=nil }
        if let link=pendingLink,link.generation == content.generation {
            onLink?(link.destination)
            DispatchQueue.main.async { [weak self] in self?.resignFirstResponder() }
            return
        }
        let p=gesture.location(in:self)
        if let note=note(at:p) { showNote(note);return }
        let origin=CGPoint(x:textContainerInset.left,y:textContainerInset.top)
        let point=CGPoint(x:p.x-origin.x,y:p.y-origin.y)
        let glyph=editorLayout.glyphIndex(for:point,in:textContainer)
        guard glyph < editorLayout.numberOfGlyphs else { return }
        let character=editorLayout.characterIndexForGlyph(at:glyph)
        let hit=editorLayout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:textContainer).insetBy(dx:-3,dy:-3)
        if hit.contains(point),let destination=link(at:character) {
            onLink?(destination)
            DispatchQueue.main.async { [weak self] in self?.resignFirstResponder() }
            return
        }
        let style=Style.of(textStorage.attribute(.plainStyle,at:character,effectiveRange:nil))
        if isEditable,style.contains(.box) { selectedRange=NSRange(location:character,length:0);run(.tickTask);return }
    }
    fileprivate func receivesActionTap(_ touch:UITouch) -> Bool {
        pendingLink=nil
        var target=touch.view
        while let view=target,view !== self {
            if view is UIControl { return false }
            target=view.superview
        }
        let p=touch.location(in:self)
        if note(at:p) != nil { return true }
        // Native text hit-testing follows null/control glyphs correctly after a hidden note.
        if let position=closestPosition(to:p),caretRect(for:position).insetBy(dx:-10,dy:-3).contains(p) {
            let character=offset(from:beginningOfDocument,to:position)
            if let destination=link(at:character) ?? (character > 0 ? link(at:character-1) : nil) {
                pendingLink=(destination,content.generation);return true
            }
        }
        let point=CGPoint(x:p.x-textContainerInset.left,y:p.y-textContainerInset.top)
        let glyph=editorLayout.glyphIndex(for:point,in:textContainer)
        guard glyph < editorLayout.numberOfGlyphs else { return false }
        let hit=editorLayout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:textContainer).insetBy(dx:-3,dy:-3)
        guard hit.contains(point) else { return false }
        let character=editorLayout.characterIndexForGlyph(at:glyph)
        if let destination=link(at:character) {
            pendingLink=(destination,content.generation);return true
        }
        return Style.of(textStorage.attribute(.plainStyle,at:character,effectiveRange:nil)).contains(.box)
    }
    @discardableResult
    package func apply(_ change: FormatEdit.Change) -> Bool {
        guard isEditable, change.range.location >= 0, NSMaxRange(change.range) <= textStorage.length else { return false }
        let previous=(source as NSString).substring(with:change.range), selection=selectedRange
        // UITextInput.replace may apply keyboard substitutions even to command text. Commands
        // write their exact Markdown and register the inverse as one ordinary undoable edit.
        armed=true
        undoManager?.beginUndoGrouping()
        undoManager?.registerUndo(withTarget:self) { editor in
            editor.apply(FormatEdit.Change(range:NSRange(location:change.range.location,length:(change.text as NSString).length),text:previous,selection:selection))
        }
        textStorage.replaceCharacters(in:change.range,with:change.text)
        undoManager?.endUndoGrouping()
        selectedRange=change.selection;content.restyleNow();updateReveal(immediate:true)
        updateSelectionBar();onTextChange?()
        return true
    }
    package func run(_ command: FormatEdit.Command) {
        guard !isYAML else { return }
        content.restyleNow()
        if let change=FormatEdit.edit(command,selection:selectedRange,text:source as NSString,clipboard:command == .link ? UIPasteboard.general.string : nil,codeBlocks:content.codeBlocks) { apply(change) }
    }
    public func bold() { run(.bold) }
    public func italic() { run(.italic) }
    public func strikethrough() { run(.strikethrough) }
    public func makeLink() { run(.link) }
    public func insertTask() { run(.taskList) }
    public func insertTable() {
        guard isEditable,!isYAML else { return };content.restyleNow()
        guard let change=TableEdit.insertTable(selection:selectedRange,text:source as NSString,styles:content.styles,tables:content.tables,body:content.body),let range=change.range else { return }
        apply(FormatEdit.Change(range:range,text:change.text,selection:NSRange(location:change.caret,length:0)))
    }
    public func indent(out:Bool) {
        guard isEditable,!isYAML else { return };content.restyleNow()
        switch ListEdit.outcome(out ? .backtab : .tab,selection:selectedRange,text:source as NSString,styles:content.styles,codeBlocks:content.codeBlocks,tables:content.tables,body:content.body) {
        case .change(let change): apply(change)
        case .still: break
        case .plain:
            let line=(source as NSString).lineRange(for:selectedRange)
            if out {
                let raw=(source as NSString).substring(with:line),count=raw.prefix(4).prefix(while:{ $0 == " " }).utf16.count
                if count > 0 { apply(FormatEdit.Change(range:NSRange(location:line.location,length:count),text:"",selection:NSRange(location:max(line.location,selectedRange.location-count),length:0))) }
            } else { apply(FormatEdit.Change(range:NSRange(location:line.location,length:0),text:"    ",selection:NSRange(location:selectedRange.location+4,length:selectedRange.length))) }
        }
    }
    public func applySourceEdits(_ edits:[LineMerge.Edit]) {
        applyingEdits=true
        undoManager?.beginUndoGrouping()
        for edit in edits.reversed() {
            guard let start=position(from:beginningOfDocument,offset:edit.range.location),let end=position(from:start,offset:edit.range.length),let range=textRange(from:start,to:end) else { continue }
            replace(range,withText:edit.text)
        }
        undoManager?.endUndoGrouping()
        applyingEdits=false
        content.restyleNow();updateReveal(immediate:true);onTextChange?()
    }
    public func jump(toAnchor anchor:String) {
        let headings=content.styledHeadings(),anchors=Contents.anchors(headings)
        if let index=anchors.firstIndex(of:anchor) { jump(to:headings[index].lineStart) }
    }
    package func didDrawText() { onDisplay?() }
    private func layoutCodeButtons() {
        codeButtons.forEach { $0.removeFromSuperview() };codeButtons=[]
        for block in content.codeBlocks where block.hasCode && block.range.location < textStorage.length {
            let glyph=editorLayout.glyphIndexForCharacter(at:block.range.location)
            let rect=editorLayout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            let button=UIButton(type:.system)
            button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize:13,weight:.regular),forImageIn:.normal)
            button.setImage(UIImage(systemName:"doc.on.doc"),for:.normal);button.tintColor=Theme.secondary;button.accessibilityLabel="Copy code"
            button.frame=CGRect(x:textContainerInset.left+rect.maxX-textContainer.lineFragmentPadding-36,y:textContainerInset.top+rect.minY+4,width:30,height:30)
            button.addAction(UIAction { [weak button] _ in UIPasteboard.general.string=block.copied;button?.setImage(UIImage(systemName:"checkmark"),for:.normal);DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { [weak button] in button?.setImage(UIImage(systemName:"doc.on.doc"),for:.normal) } },for:.touchUpInside)
            addSubview(button);codeButtons.append(button)
        }
    }
    public func setConflicts(_ values:[Conflict],decision:@escaping(Int,Bool)->Void) {
        decideConflict=decision
        guard values != phoneConflicts || conflictWidth != bounds.width else { return }
        phoneConflicts=values;conflictWidth=bounds.width
        conflictViews.forEach { $0.view.removeFromSuperview() };conflictViews=[]
        let width=max(100,bounds.width-textContainerInset.left-textContainerInset.right)
        for conflict in values {
            let stack=UIStackView();stack.axis = .vertical;stack.spacing=8
            stack.isLayoutMarginsRelativeArrangement=true;stack.layoutMargins=UIEdgeInsets(top:12,left:12,bottom:12,right:12)
            stack.layer.cornerRadius=10
            let range=NSIntersectionRange(conflict.range,NSRange(location:0,length:textStorage.length))
            for (title,value) in [("Yours",(source as NSString).substring(with:range)),("On Mac",conflict.theirs)] {
                let label=UILabel();label.font = .systemFont(ofSize:13);label.numberOfLines=0;label.text=title+"\n"+value
                stack.addArrangedSubview(label)
            }
            let actions=UIStackView();actions.distribution = .fillEqually
            for (title,take) in [("Keep yours",false),("Take Mac's",true)] {
                let button=UIButton(type:.system);button.setTitle(title,for:.normal)
                button.addAction(UIAction { [weak self] _ in self?.decideConflict?(conflict.id,take) },for:.touchUpInside);actions.addArrangedSubview(button)
            }
            stack.addArrangedSubview(actions);paint(stack)
            let height=stack.systemLayoutSizeFitting(CGSize(width:width,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
            conflictViews.append((conflict,stack,height));addSubview(stack)
        }
        typesetting.phoneConflictRoom={ [weak self] chars,_ in self?.conflictViews.reduce(0) { total,item in
            let end=max(item.conflict.range.location,NSMaxRange(item.conflict.range)-1)
            return total+(NSLocationInRange(end,chars) ? item.height+12 : 0)
        } ?? 0 }
        editorLayout.invalidateLayout(forCharacterRange:NSRange(location:0,length:textStorage.length),actualCharacterRange:nil)
        editorLayout.phoneTables.invalidate();setNeedsLayout()
    }
    private func layoutConflictViews() {
        var roomByLine:[Int:CGFloat]=[:]
        for item in conflictViews {
            let at=min(max(0,NSMaxRange(item.conflict.range)-1),max(0,textStorage.length-1))
            guard textStorage.length > 0 else { continue }
            let glyph=editorLayout.glyphIndexForCharacter(at:at)
            let used=editorLayout.lineFragmentUsedRect(forGlyphAt:glyph,effectiveRange:nil)
            let line=(source as NSString).lineRange(for:NSRange(location:at,length:0))
            var bottom=used.maxY
            if content.wrappedRow(at:line.location) != nil {
                editorLayout.enumerateLineFragments(forGlyphRange:editorLayout.glyphRange(forCharacterRange:line,actualCharacterRange:nil)) { _,used,_,_,_ in bottom=max(bottom,used.maxY) }
            }
            item.view.frame=CGRect(x:textContainerInset.left,y:bottom+textContainerInset.top+6+(roomByLine[line.location] ?? 0),width:max(100,bounds.width-textContainerInset.left-textContainerInset.right),height:item.height)
            roomByLine[line.location,default:0] += item.height+12
        }
    }
    private var scrollingTable = false
    func updateTableSize() {
        editorLayout.phoneTables.arrange()
        let bottom=editorLayout.phoneTables.documentBottom
        if bottom > 0 {
            let height=max(bounds.height,bottom+textContainerInset.top+textContainerInset.bottom)
            if contentSize.height != height { contentSize=CGSize(width:contentSize.width,height:height) }
        }
    }
    private func revealTableCaret(at range:NSRange?=nil) {
        let target=range ?? selectedRange
        guard !scrollingTable,!isTracking,!isDragging,!isDecelerating, content.wrappedRow(at:(source as NSString).lineRange(for:NSRange(location:min(target.location,textStorage.length),length:0)).location) != nil,
              let end=position(from:beginningOfDocument,offset:min(NSMaxRange(target),textStorage.length)) else { return }
        scrollingTable=true
        defer { scrollingTable=false }
        updateTableSize()
        let rect=caretRect(for:end).insetBy(dx:-4,dy:-8)
        scrollRectToVisible(rect,animated:false)
        var y=contentOffset.y
        if rect.maxY > y+bounds.height-adjustedContentInset.bottom { y=rect.maxY-bounds.height+adjustedContentInset.bottom }
        if rect.minY < y+adjustedContentInset.top { y=rect.minY-adjustedContentInset.top }
        y=max(-adjustedContentInset.top,min(y,max(-adjustedContentInset.top,contentSize.height-bounds.height+adjustedContentInset.bottom)))
        if y != contentOffset.y { setContentOffset(CGPoint(x:contentOffset.x,y:y),animated:false) }

    }
    public override func insertText(_ text: String) {
        super.insertText(text)
        revealTableCaret()
    }
    public override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        revealTableCaret(at:range)
    }
    public override func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        if direction == .up || direction == .down {
            let sourceOffset=self.offset(from:beginningOfDocument,to:position)
            if let target=editorLayout.phoneTables.vertical(from:sourceOffset,down:(direction == .down) == (offset >= 0),count:abs(offset)) {
                return super.position(from:beginningOfDocument,offset:target)
            }
        }
        return super.position(from:position,in:direction,offset:offset)
    }
    public override func caretRect(for position: UITextPosition) -> CGRect {
        editorLayout.phoneTables.arrange()
        var rect=super.caretRect(for:position)
        let at=offset(from:beginningOfDocument,to:position)
        if at >= 0,at < textStorage.length {
            let glyph=editorLayout.glyphIndexForCharacter(at:at)
            let used=editorLayout.lineFragmentUsedRect(forGlyphAt:glyph,effectiveRange:nil)
            if used.height > 0,rect.height > used.height+1 { rect.origin.y=used.minY+textContainerInset.top;rect.size.height=used.height }
        }
        return rect
    }
    public override func firstRect(for range: UITextRange) -> CGRect {
        editorLayout.phoneTables.arrange()
        return super.firstRect(for:range)
    }
    public func jump(to position: Int) {
        selectedRange=NSRange(location:min(max(0,position),textStorage.length),length:0)
        layoutIfNeeded()
        editorLayout.ensureLayout(for:textContainer)
        updateTableSize()
        guard let target=self.position(from:beginningOfDocument,offset:selectedRange.location) else { return }
        let top=caretRect(for:target).minY-adjustedContentInset.top
        let end=max(-adjustedContentInset.top,contentSize.height-bounds.height+adjustedContentInset.bottom)
        setContentOffset(CGPoint(x:contentOffset.x,y:max(-adjustedContentInset.top,min(top,end))),animated:false)
    }
}
// UIScrollView is its own pan delegate. Keep custom tap rules off the text view
// so they cannot filter ordinary-text pans or change native selection arbitration.
@MainActor
private final class PhoneTapDelegate:NSObject,UIGestureRecognizerDelegate {
    weak var editor:PlainPhoneEditor?
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        editor?.receivesActionTap(touch) ?? false
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
        other !== editor?.panGestureRecognizer
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRequireFailureOf other:UIGestureRecognizer) -> Bool {
        (other as? UITapGestureRecognizer).map { $0.numberOfTapsRequired > 1 } ?? false
    }
}
#endif
