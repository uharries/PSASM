class Tokenizer {
	[InputFileStack]$fileStack
	# Every character read so far, in order across files ($inputCount of them), so UnGetChar() can step back.
	# A plain array, as List[char].Add() costs about a hundred times more than an array store from PowerShell.
	[char[]]$InputData
	[int]$inputCount
	[int]$cpos
	[bool]$lastReadWasEOF	# The last GetChar() hit EOF and consumed nothing
	[int]$tokenStart
	[int]$tline
	[int]$tcolumn
	[int]$tfileid
	[string]$tfile
	[System.Collections.Generic.List[Object]]$tokens # Apparently the <T> needs to be Object, if the type is custom - can be of custom type when the object is initialized
	[System.Collections.Generic.Stack[int]]$ScopeStack
	[MultiLevelCounter]$classCounter
	[bool]$sawQuestionMark
	[hashtable]$state
	[hashtable]$PendingDirective
	# The character and word tests (see globals/common.ps1), as fields: quicker to reach than script variables
	hidden [bool[]]$isDigit
	hidden [bool[]]$isHex
	hidden [bool[]]$isBin
	hidden [bool[]]$isIdentifier
	hidden [bool[]]$isIdentifierStart
	hidden [bool[]]$isWordChar
	hidden [bool[]]$isWhiteSpace
	hidden [hashtable]$isPSKeyword
	hidden [hashtable]$isPSASMFunction
	hidden [hashtable]$isMnemonic

	Tokenizer([InputFileStack]$fileStack) {
		$this.fileStack = $fileStack
		$this.InputData = [char[]]::new(4096)
		$this.inputCount = 0
		$this.isDigit = $script:IsDigit
		$this.isHex = $script:IsHex
		$this.isBin = $script:IsBin
		$this.isIdentifier = $script:IsIdentifier
		$this.isIdentifierStart = $script:IsIdentifierStart
		$this.isWordChar = $script:IsWordChar
		$this.isWhiteSpace = $script:IsWhiteSpace
		$this.isPSKeyword = $script:IsPSKeyword
		$this.isPSASMFunction = $script:IsPSASMFunction
		$this.isMnemonic = $script:IsMnemonic
		$this.cpos = 0
		$this.tokenStart = 0
		$this.tokens = [System.Collections.Generic.List[Token]]::new()
		$this.ScopeStack = [System.Collections.Generic.Stack[int]]::new()
		$this.classCounter = [MultiLevelCounter]::new(2)
		$this.sawQuestionMark = $false
		$this.PendingDirective = $null
		$this.state = @{}
		$this.Tokenize()
	}

	Tokenizer() {}

	[void] SetState([string]$key) {
		$this.state[$key] = $true
	}

	[void] UnsetState([string]$key) {
		$this.state[$key] = $false
	}

	[bool] GetState([string]$key) {
		return [bool]$this.state[$key]
	}

	[string] PeekCharsBackUntil([char[]]$c) {
		# Walk backwards from current cpos until one of $c is found
		$pos = $this.cpos - 1
		$sb = [System.Text.StringBuilder]::new()
		while ($pos -ge 0) {
			$ch = $this.InputData[$pos]
			if ($c -contains $ch) { break }
			$sb.Insert(0, $ch) | Out-Null
			$pos--
		}
		return $sb.ToString()
	}

	# PeekChar() and GetChar() do what InputFileStack.PeekChar()/ReadChar() and InputFileContext.PeekChar()/ReadChar()
	# do, written out here: they run for every character, and each method call costs more than all the rest
	[char] PeekChar() {
		$p = $this.cpos
		if ($p -lt $this.inputCount) {
			return $this.InputData[$p] # same index, no increment
		}
		$fs = $this.fileStack
		$ctx = $fs.Current
		while ($null -ne $ctx) {
			$i = $ctx.Index
			if ($i -lt $ctx.Length) {
				$ch = $ctx.Content[$i]
				if ([int]$ch -ne 0) { return $ch }
			}
			# The end of this file (or a NUL in it): back to the file that included it
			$fs.PopFile()
			$ctx = $fs.Current
		}
		return 0   # EOF sentinel
	}

	[void] SkipChar() {
		[void]$this.GetChar()
	}

	[char] GetChar() {
		# Always read from the file, to update its position, even when the character is already in InputData
		$fs = $this.fileStack
		$ctx = $fs.Current
		while ($null -ne $ctx) {
			$i = $ctx.Index
			if ($i -lt $ctx.Length) {
				$ch = $ctx.Content[$i]
				$ctx.Index = $i + 1
				$code = [int]$ch
				if ($code -eq 10 -or $code -eq 8232 -or $code -eq 8233) {
					# newline family
					$ctx.Line++
					$ctx.Column = 1
					$ch = [char]10
				} else {
					# normal char, incl CR
					$ctx.Column++
				}
				if ($code -ne 0) {
					$this.lastReadWasEOF = $false
					$p = $this.cpos
					if ($p -ge $this.inputCount) {
						if ($p -ge $this.InputData.Length) {
							$bigger = [char[]]::new($this.InputData.Length * 2)
							[Array]::Copy($this.InputData, $bigger, $p)
							$this.InputData = $bigger
						}
						$this.InputData[$p] = $ch
						$this.inputCount = $p + 1
					}
					$this.cpos = $p + 1
					return $this.InputData[$p]
				}
			}
			# The end of this file (or a NUL in it): back to the file that included it
			$fs.PopFile()
			$ctx = $fs.Current
		}
		$this.lastReadWasEOF = $true
		return 0
	}

	[void] UnGetChar() {
		# Nothing was consumed by a read that hit EOF, so there is nothing to unget.
		# (Checking PeekChar() here instead would also refuse to unget the last char in the input.)
		if ($this.lastReadWasEOF) {
			$this.lastReadWasEOF = $false
			return
		}
		if ($this.cpos -gt 0) {
			$this.fileStack.Current?.UnReadChar()
			$this.cpos--
		}
	}

	# The text from the token's start to the current position
	[string] Lexeme() {
		$len = $this.cpos - $this.tokenStart
		if ($len -le 0) {
			# As it always was (a range backwards); doesn't happen
			return ($this.InputData[$this.tokenStart..($this.cpos-1)] -join '')
		}
		$len = [Math]::Min($len, $this.inputCount - $this.tokenStart)
		if ($len -le 0) { return '' }
		return [string]::new($this.InputData, $this.tokenStart, $len)
	}

	[Token] NewToken([TokenType]$tokenType) {
		$lexeme = $this.Lexeme()

		$extent = [SourceExtent]::new()
		$extent.FileId = $this.tfileid
		$extent.Filename = $this.tfile
		$extent.Index = $this.tokenStart
		$extent.Line = $this.tline
		$extent.Column = $this.tcolumn
		$extent.Length = $this.cpos - $this.tokenStart

		$token = [Token]::new()
		$token.Type = $tokenType
		$token.Value = $lexeme
		$token.Extent = $extent
		return $token
	}

	[token] ScanNewLine([char]$c) {
		if($c -eq "`r" -and $this.PeekChar() -eq "`n") {
			$this.SkipChar()
		}
		$this.HandlePendingDirective()
		return $this.NewToken([TokenType]::NewLine)
	}

	[Token] ScanBlockComment([TokenType]$tokenType) {
		$this.SkipChar()
		$open, $close = $tokenType -eq [TokenType]::CStyleBlockComment ? '/*', '*/' : '<#', '#>'
		while ($true) {
			$c = $this.GetChar()
			# The end of the file (as while typing <# before #>): an error, not a loop forever
			if ($this.lastReadWasEOF) {
				throw "Comment $open is never closed with ${close} at line $($this.tline), column $($this.tcolumn) in '$($this.tfile)'"
			}
			if ($c -eq $close[0] -and $this.PeekChar() -eq $close[1]) { break }
		}
		$this.SkipChar()
		return $this.NewToken($tokenType)
	}

	[Token] ScanLineComment([TokenType]$tokenType) {
		while($this.GetChar() -notin 0,"`r", "`n") {}
		$this.UnGetChar()
		return $this.NewToken($tokenType)
	}

	[Token] ScanDirective($str) {
		switch -regex ($str) {
			'^\.include$'		{ $this.PendingDirective = @{Directive=$str; Index=$this.tokens.Count }}
			'^\.incdir$'		{ $this.PendingDirective = @{Directive=$str; Index=$this.tokens.Count }}
			'^\.includeonce$'	{ $this.FileStack.MarkCurrentFileIncludeOnce() }
		}
		return $this.NewToken([TokenType]::Directive)
	}

	# Runs action; an error from it is rethrown with the position of token
	hidden [void] AtToken([Token]$token, [scriptblock]$action) {
		try {
			& $action
		} catch {
			$e = $token.Extent
			throw "$($_.Exception.Message) at line $($e.Line), column $($e.Column) in '$($e.Filename)'"
		}
	}

	[void] HandlePendingDirective() {
		if ($this.PendingDirective) {
			switch ($this.PendingDirective.Directive) {
				'.include' {
					for ($i = $this.PendingDirective.Index+1; $i -lt $this.tokens.Count; $i++) {
						if ($this.tokens[$i].Type -in [TokenType]::StringLiteral, [TokenType]::StringExpandable) {
							$file = & { $ExecutionContext.InvokeCommand.ExpandString($this.tokens[$i].Value.Trim('"''')) }
							if ($file -ne '') {
								$this.AtToken($this.tokens[$i], { $this.FileStack.PushFile($file) })
							}
						}
					}
					$this.PendingDirective = $null
					break
				}
				'.incdir' {
					for ($i = $this.PendingDirective.Index+1; $i -lt $this.tokens.Count; $i++) {
						if ($this.tokens[$i].Type -in [TokenType]::StringLiteral, [TokenType]::StringExpandable) {
							$file = & { $ExecutionContext.InvokeCommand.ExpandString($this.tokens[$i].Value.Trim('"''')) }
							if ($file -ne '') {
								$this.AtToken($this.tokens[$i], { $this.FileStack.AddIncludeDir($file) })
							}
						}
					}
					$this.PendingDirective = $null
					break
				}
			}
		}
	}

	[Token] ScanStringLiteral() {
		while(1) {
			$c = $this.GetChar()
			if($c -eq "'" -and $this.PeekChar() -eq "'") {
				$this.SkipChar()
				continue
			}
			if($c -eq "``" -and $this.PeekChar() -in "'","``") {
				$this.SkipChar()
				continue
			}
			if($c -eq "'") {
				break
			}
		}
		return $this.NewToken([TokenType]::StringLiteral)
	}

	# Well, this is obviously not expandable yet, so....  add to to-do list
	[Token] ScanStringExpandable() {
		while(1) {
			$c = $this.GetChar()
			if($c -eq '"' -and $this.PeekChar() -eq '"') {
				$this.SkipChar()
				continue
			}
			if($c -eq "``" -and $this.PeekChar() -in '"',"``") {
				$this.SkipChar()
				continue
			}
			if($c -eq '"') {
				break
			}
		}
		return $this.NewToken([TokenType]::StringExpandable)
	}

	[Token] ScanIdentifier() {
		while($this.isWordChar[$this.GetChar()]) {}
		$this.UnGetChar()
		if($this.PeekChar() -eq ':' -and $this.tokens[-1].Type -eq [TokenType]::Minus) {
			$this.SkipChar()
			return $this.NewToken([TokenType]::PSFunctionParameter)
		}
		if($this.PeekChar() -eq ':') {
			$this.SkipChar()
			return $this.NewToken([TokenType]::Label)
		}
		if ($this.classCounter.Counters[0] -gt 0 -and $this.classCounter.Counters[1] -eq 1) {
			# We're in a class, only methods and properties allowed here.. not sure how to handle props yet ;-)
			# This is necessary to avoid macros being misinterpreted as methods, when used in classes
			# and classes can be nested, that's why the MultiLevelCounter class is used - 0: class level, 1: scope level - and methods only exist at scope level 1
			# return $this.NewToken([TokenType]::PSClassMethod)
		}
		$str = $this.Lexeme()
		if($this.isPSKeyword[$str]) {
			return $this.ScanPSKeyword()
		}
		if($this.isPSASMFunction[$str]) {
			return $this.ScanDirective($str)
		}
		# The whole identifier is a mnemonic (it took every word character, so a mnemonic at its start is all of it)
		if($this.isMnemonic[$str] -and $this.tokens[-1].Type -ne [TokenType]::Minus) {
			# return $this.ScanMnemonic()
			return $this.NewToken([TokenType]::Mnemonic)
		}
		return $this.NewToken([TokenType]::Identifier)
	}

	[Token] ScanPSKeyword() {
		switch($this.Lexeme()) {
			"class" { $this.classCounter.Inc(0) }
		}
		return $this.NewToken([TokenType]::PSKeyword)
	}

	[Token] ScanNumber() {
		if($this.PeekChar() -eq 'x') {
			$this.SkipChar()
			while($this.isHex[$this.GetChar()]) {}
			$this.UnGetChar()
			return $this.NewToken([TokenType]::NumericLiteral)
		}
		if($this.PeekChar() -eq 'b') {
			$this.SkipChar()
			while($this.GetChar() -in '0','1') {}
			$this.UnGetChar()
			return $this.NewToken([TokenType]::NumericLiteral)
		}
		if($this.PeekChar() -eq '.') {
			$this.SkipChar()
			if($this.PeekChar() -eq '.') {
				$this.UnGetChar()
				return $this.NewToken([TokenType]::NumericLiteral)
			}
			while($this.isDigit[$this.GetChar()]) {}
			$this.UnGetChar()
			return $this.NewToken([TokenType]::NumericLiteral)
		}
		while($this.isDigit[$this.GetChar()]) {}
		$this.UnGetChar()
		return $this.NewToken([TokenType]::NumericLiteral)
	}

	[Token] ScanVariable() {
		while($this.isIdentifier[$this.GetChar()]) {}
		$this.UnGetChar()
		return $this.NewToken([TokenType]::PSVariable)
	}

	[Token] ScanMember() {
		if ($this.GetChar() -eq ':') {
			$c = $this.PeekChar()
			if ($c -in '+','-') {
				while($this.GetChar() -eq $c) {}
				$this.UnGetChar()
				$p = $this.PeekChar()
				if($p -eq '$' -or $this.isIdentifier[$p]) {
					$this.UnGetChar()
				}
			}
		} else {
			while($this.isIdentifier[$this.GetChar()]) {}
			$this.UnGetChar()
		}
		return $this.NewToken([TokenType]::Member)
	}


	[Token] NextToken() {
		$this.tokenStart = $this.cpos
		# Where it starts: the current file's position (CurrentContext() without a hashtable each time)
		$ctx = $this.fileStack.Current
		if ($null -ne $ctx) {
			$this.tline = $ctx.Line
			$this.tcolumn = $ctx.Column
			$this.tfileid = $ctx.Id
			$this.tfile = $ctx.FilePath
		} else {
			$this.tline = 0
			$this.tcolumn = 0
			$this.tfileid = 0
			$this.tfile = $null
		}
		[char]$c = $this.GetChar()
		# The most common characters first, without the switch: it compares a letter with every case before
		# it reaches the last (none of the cases before it match letters, whitespace or digits)
		if ($this.isIdentifierStart[$c]) { return $this.ScanIdentifier() }
		if ($this.isWhiteSpace[$c]) { return $this.NewToken([TokenType]::WhiteSpace) }
		if ($this.isDigit[$c]) { return $this.ScanNumber() }
		switch($c) {
			'/' {
				switch($this.PeekChar()) {
					'*' {return $this.ScanBlockComment([TokenType]::CStyleBlockComment)}
					'/' {return $this.ScanLineComment([TokenType]::CStyleLineComment)}
				}
			}
			'<' {
				if($this.PeekChar() -eq '#') {
					return $this.ScanBlockComment([TokenType]::PSBlockComment)
				}
				return $this.NewToken([TokenType]::LAngle)
			}
			'#' {
				# The immediate operand marker only at the start of the operand of an instruction that has an
				# immediate mode (lda #1, lda :#0, lda /* x */ #1); anywhere else a comment (nop # x, sta $d020 # x)
				$i = -1
				while ($this.tokens[$i].Type -in [TokenType]::WhiteSpace, [TokenType]::CStyleBlockComment, [TokenType]::PSBlockComment, [TokenType]::Label, [TokenType]::AnonymousLabel) {
					$i--
				}
				$prev = $this.tokens[$i]
				if ($prev.Type -eq [TokenType]::Mnemonic -and [MOS6502]::OpCodes[$prev.Value]?.ContainsKey('Immediate')) {
					return $this.NewToken([TokenType]::Hash)
				}
				return $this.ScanLineComment([TokenType]::PSLineComment)
			}
			'>' {return $this.NewToken([TokenType]::RAngle)}
			'(' {return $this.NewToken([TokenType]::LParen)}
			')' {return $this.NewToken([TokenType]::RParen)}
			'[' {return $this.NewToken([TokenType]::LBracket)}
			']' {return $this.NewToken([TokenType]::RBracket)}
			'{' {
					if ($this.classCounter.Counters[0] -gt 0) {
						$this.classCounter.Inc(1)
					}
					return $this.NewToken([TokenType]::LCurly)
				}
			'}' {
					if ($this.classCounter.Counters[0] -gt 0) {
						$this.classCounter.Dec(1)
						if ($this.classCounter.Counters[1] -eq 0) {
							$this.classCounter.Dec(0)
						}
					}
					return $this.NewToken([TokenType]::RCurly)
				}
			'+' {return $this.NewToken([TokenType]::Plus)}
			'-' {return $this.NewToken([TokenType]::Minus)}
			'/' {return $this.NewToken([TokenType]::Divide)}
			'*' {return $this.NewToken([TokenType]::Asterisk)}
			'%' {
					$i = -1
					while ($this.tokens[$i].Type -in [TokenType]::WhiteSpace, [TokenType]::CStyleBlockComment, [TokenType]::PSBlockComment) {
						$i--
					}
					$prev = $this.tokens[$i] # Previous non-whitespace, non-block-comment token

					if($prev.Type -in $null, [TokenType]::NewLine, [TokenType]::SemiColon, [TokenType]::LCurly, [TokenType]::LParen, [TokenType]::LAngle, [TokenType]::RAngle, [TokenType]::LBracket, [TokenType]::Directive, [TokenType]::Mnemonic, [TokenType]::Hash, [TokenType]::Comma, [TokenType]::Divide, [TokenType]::Equals, [TokenType]::Minus, [TokenType]::Modulo, [TokenType]::Plus, [TokenType]::Asterisk, [TokenType]::TernaryColon, [TokenType]::QuestionMark) {
						# Unary % operator, treat as start of binary number
						$cnt=0
						while($this.isBin[$this.GetChar()]) {$cnt++}
						$this.UnGetChar()
						if($cnt -gt 0 -and $this.PeekChar() -match '^\W') {
							return $this.NewToken([TokenType]::NumericLiteral)
						} else {
							throw "Unexpected character '$($this.PeekChar())' after binary literal at line $($this.tline), column $($this.tcolumn) in '$($this.tfile)'"
						}
					} else {
						# Else assume binary modulo operator or Foreach-Object alias, both represented by the same token type and disambiguated in the ps parser
						return $this.NewToken([TokenType]::Modulo)
					}
				}
			'=' {return $this.NewToken([TokenType]::Equals)}
			',' {return $this.NewToken([TokenType]::Comma)}
			'|' {return $this.NewToken([TokenType]::Pipe)}

			"'" {
				return $this.ScanStringLiteral()
			}
			'"' {
				return $this.ScanStringExpandable()
			}

			{$_ -in " ","`t","`f","`v"} {
				return $this.NewToken([TokenType]::WhiteSpace)
			}
			"`n" {return $this.ScanNewline($c)}
			"`r" {return $this.ScanNewline($c)}
			';' {
				$this.HandlePendingDirective()
				return $this.NewToken([TokenType]::SemiColon)
			}
			'.' {
				if($this.PeekChar() -match '^[_a-z:]') {
					if($this.tokens[-1].Type -in [TokenType]::WhiteSpace, [TokenType]::NewLine, [TokenType]::SemiColon, [TokenType]::LCurly, [TokenType]::LParen, $null) {
						return $this.ScanIdentifier() # Identifiers can start with a . and not all directives start with a . so ScanIdentifier is used to figure out if it's a directive or not
					}
					return $this.ScanMember()
				}
				if($this.PeekChar() -eq '.') {
					$this.SkipChar()
					return $this.NewToken([TokenType]::DotDot)
				}
				return $this.NewToken([TokenType]::Dot)
			}
			':' {
				if ($this.sawQuestionMark) {
					$this.sawQuestionMark = $false
					return $this.NewToken([TokenType]::TernaryColon)
				}
				$c1 = $this.PeekChar()
				if($c1 -eq '+' -or $c1 -eq '-') {
					while($this.GetChar() -eq $c1) {}
					$this.UnGetChar()
					$p = $this.PeekChar()
					if($p -eq '$' -or $this.isIdentifier[$p]) {
						$this.UnGetChar()
					}
					return $this.NewToken([TokenType]::AnonymousReference)
				}
				if($c1 -eq ':') {
					$this.SkipChar()
					return $this.NewToken([TokenType]::ColonColon)
				}
				return $this.NewToken([TokenType]::AnonymousLabel)
			}
			{$this.isDigit[$_]} {
				return $this.ScanNumber()
			}
			'$' {
				### No good way in the tokenizer to detect all the valid places a $xxxx number could exist
				### e.g. as parameters in macros, so for now just treat $xxxx anywhere as a hex number
				# $i=-1
				# while($this.tokens[$i].Type -notin $null, [TokenType]::SemiColon, [TokenType]::NewLine){
				# 	if($this.tokens[$i--].Type -in [TokenType]::Mnemonic, [TokenType]::Directive) {
						$cnt=0
						while($this.isHex[$this.GetChar()]) {$cnt++}
						$this.UnGetChar()
						if($cnt -gt 0 -and $this.PeekChar() -match '^\W') {
							return $this.NewToken([TokenType]::NumericLiteral)
						} else {
							# return $this.ScanVariable()
						}
				# 	}
				# }
				return $this.ScanVariable()
			}
			'?' {
				if ($this.PeekChar() -eq '?') {
					$this.SkipChar()
					return $this.NewToken([TokenType]::NullCoalesce)
				}
				if ($this.PeekChar() -eq '.') {
					$this.SkipChar()
					return $this.NewToken([TokenType]::NullConditionalProperty)
				}
				if ($this.PeekChar() -eq '[') {
					$this.SkipChar()
					return $this.NewToken([TokenType]::NullConditionalIndex)
				}
				$this.sawQuestionMark = $true
				return $this.NewToken([TokenType]::QuestionMark)
			}
			'@' {
				return $this.NewToken([TokenType]::AtSymbol)
			}

			{$this.isIdentifierStart[$_]} {
				return $this.ScanIdentifier()
			}
			default {
				return $this.NewToken([TokenType]::Unknown)
			}
		}
		Write-Host "'$c' at $($this.cpos ) WHAT?! this should not happen."
		return $this.NewToken([TokenType]::Error)
	}

	Tokenize() {
		while($this.PeekChar() -ne 0) {
			# (Through IList: a method on a generic collection costs about 7 us from PowerShell, through the interface under 2 us)
			[void]([System.Collections.IList]$this.tokens).Add($this.NextToken())
		}
		$this.tokenStart = $this.cpos++
		$this.tokens.Add($this.NewToken([TokenType]::EOF))
	}
}
