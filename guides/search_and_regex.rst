================
Search and regex
================

Calamus has its own regex engine, a port of Kakoune's. A ``Pattern`` runs
over strings and over buffers, forward and backward, in time linear in the
length of the text.

Patterns
========

.. code-block:: crystal

   pattern = Calamus::Pattern.new(%q((?<key>\w+)=(\d+)))
   match = pattern.match("width=80").not_nil!
   match["key"]        # => "width"
   match[2]            # => "80"
   match.byte_begin(2) # => 6
   match.to_a          # => ["width=80", "width", "80"]

``Pattern.new(source, groups: true, optimize: false)`` compiles *source*
and raises ``PatternError`` (an ``ArgumentError``) when it is invalid:

.. code-block:: text

   regex parse error: unclosed parenthesis at '(<<<HERE>>>'

Without *groups* only the whole match is recorded. *optimize* compiles
longer to match faster.

=========================================  ==================================
Method                                     Returns
=========================================  ==================================
``#match(string, offset, backward:)``      the first match after *offset*,
                                           or the last before it
``#matches?(string, offset, backward:)``   whether there is one
``#each_match(string, backward:) { }``     yields every match
``#full_match(string)``                    the match of all of *string*
``#full_match?(string)``                   whether all of *string* matches
``#group_count``                           the number of groups
``#group_index(name)``                     the index of a named group
=========================================  ==================================

*offset* is a byte offset at a character start; it defaults to the start,
or the end when *backward*. Anchors and lookarounds see the whole string.

.. code-block:: crystal

   Calamus::Pattern.new(%q(\w+=\d)).match("a=1 b=2", backward: true).try &.[0] # => "b=2"

A ``PatternMatch`` gives each group by index or name: ``#[]`` raises when
the group did not take part, ``#[]?`` returns ``nil``. ``#byte_begin`` and
``#byte_end`` give offsets; ``#size`` counts groups with the whole match.

Syntax
======

The dialect is Kakoune's, close to ECMAScript:

===========================  =====================================================
Syntax                       Matches
===========================  =====================================================
``.``                        any character, newlines included
``\N``                       any character except a newline
``[abc]`` ``[^a-z]``         a character class; ``\d \w \s \h`` work inside
``\d`` ``\D``                a digit, a non-digit
``\w`` ``\W``                a word character (letter, digit, ``_``), or not
``\s`` ``\S``                whitespace, or not
``\h`` ``\H``                horizontal whitespace (no newlines), or not
``\n \r \t \f \v``           control characters
``\cX``                      the control character of letter *X*
``\xHH``                     a character by 2 hex digits
``\uHHHHHH``                 a character by 6 hex digits
``\Q...\E``                  literal text
``^`` ``$``                  the start, the end of a line
``\A`` ``\z``                the start, the end of the subject
``\b`` ``\B``                a word boundary, or not
``\K``                       resets the start of the match
``(...)``                    a capture group
``(?<name>...)``             a named capture group
``(?:...)``                  a group that does not capture
``a|b``                      either
``* + ? {n} {n,} {n,m}``     quantifiers, greedy; add ``?`` for lazy
``(?=...)`` ``(?!...)``      lookahead, negative lookahead
``(?<=...)`` ``(?<!...)``    lookbehind, negative lookbehind
``(?i)`` ``(?I)``            case-insensitive, case-sensitive from here on
``(?s)`` ``(?S)``            ``.`` matches newlines (the default), or not
===========================  =====================================================

Limits and differences from other dialects:

* POSIX classes such as ``[[:digit:]]`` are not supported; use ``\d``.
* Lookarounds hold only literals, ``.`` and character classes, without
  quantifiers or alternations.
* Explicit counts go up to 1000.
* Escaping a character that is not special raises ``PatternError``
  (``\y``); escape only ``^$\.*+?()[]{}|`` and, in classes, ``-``.

Searching a buffer
==================

The search actions take a ``Pattern``, or read the last one from the ``/``
register when given none, and store the pattern they use there:

.. code-block:: crystal

   editor = Calamus::Editor.new
   view = editor.open_view(editor.buffers.create("s", "let a = 1\nlet bb = 22\n"))

   view.run(Calamus::Actions::Search.new(Calamus::Pattern.new(%q(\d+))))
   view.selections.describe # => "1.9,1.9"
   view.run(Calamus::Actions::SearchNext.new)
   view.selections.describe # => "2.10,2.11"
   view.run(Calamus::Actions::SearchNext.new(append: true))
   view.selections.describe # => "1.9,1.9 2.10,2.11"

``Search.new(pattern = nil, register = '/', backward = false, extend = false, count = 1)``
   Selects the *count*\ th match after each selection, or before it when
   *backward*; extends to it with *extend*. Kakoune ``/`` ``?`` ``<a-/>``.

``SearchNext.new(register = '/', append = false, backward = false, count = 1)``
   Moves the main selection to the next match, or the previous one; adds it
   as the main selection with *append*. Kakoune ``n`` ``<a-n>`` ``N``.

``SelectMatches.new(pattern = nil, register = '/', group = 0)``
   Selects every match, or its capture *group*, inside the selections.
   Kakoune ``s``.

``SplitMatches.new(pattern = nil, register = '/', group = 0)``
   Splits the selections at the matches. Kakoune ``S``.

``KeepMatching.new(pattern = nil, register = '/', invert = false)``
   Keeps the selections containing a match, or those without one with
   *invert*. Kakoune ``<a-k>`` ``<a-K>``.

``UseSelectionAsPattern.new(register = '/', word_boundaries = true)``
   Stores a pattern matching the selected text, with ``\b`` around words
   when *word_boundaries*. Kakoune ``*`` ``<a-*>``.

.. code-block:: crystal

   view.run(
     Calamus::Actions::SelectAll.new,
     Calamus::Actions::SelectMatches.new(Calamus::Pattern.new(%q((\w+) =)), group: 1),
   )
   view.selections.contents # => ["a", "bb"]

Searches wrap around the buffer. They raise ``ActionError`` (``no search
pattern``) when there is no pattern, and ``NoSelectionsError`` when
nothing matches, leaving the selections as they were.

Selections captured by a search keep their groups
(``Selection#captures``); ``Actions::Paste`` and ``InsertRegister`` read
them through the ``0``–``9`` registers.

Without a view
--------------

``SelectionList`` searches directly with ``#search``, ``#search_next`` and
``#keep_matching``; ``Selectors.matches``, ``Selectors.split`` and
``Selectors.next_match`` return selections without changing a list:

.. code-block:: crystal

   list = Calamus::SelectionList.parse(buffer, "1.1,1.1")
   list.search(Calamus::Pattern.new("bb"))
   Calamus::Selectors.next_match(buffer, list.main, Calamus::Pattern.new(%q(\d+)), backward: true)
