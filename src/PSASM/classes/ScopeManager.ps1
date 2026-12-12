class ScopeManager {
	[int]$nextScopeId = 0
	[System.Collections.Generic.Stack[int]]$scopeStack
	[System.Collections.Generic.List[object]]$scopes
	# Which scope each source index is in, innermost (see GetScopeByIndex); rebuilt when scopes change
	hidden [int[]]$scopeAt
	hidden [System.Collections.Generic.Dictionary[int,object]]$byStart


	ScopeManager() {
		$this.scopeStack = [System.Collections.Generic.Stack[int]]::new()
		$this.scopes = [System.Collections.Generic.List[Scope]]::new()
		$extent = [SourceExtent]::new()
		$extent.FileId = $null
		$extent.Filename = $null
		$extent.Index = 0
		$extent.Line = 1
		$extent.Column = 1
		$extent.Length = $null
		$this.EnterNewScope($extent)
	}


	[void] EnterNewScope([string]$name, [SourceExtent]$extent) {
		$scope = [Scope]::new()
		$scope.id = $this.nextScopeId++
		$scope.Name = $name
		$scope.parentId = if ($this.scopeStack.Count -gt 0) { $this.scopeStack.Peek() } else { 0 }
		$scope.startIndex = $extent.Index
		$scope.StartLine = $extent.Line
		$scope.StartColumn = $extent.Column
		$scope.Filename = $extent.Filename
		if ($name -ne '' -and $this.scopes.Where({$_.Name -eq $scope.name -and $_.ParentId -eq $scope.ParentId})) {
			throw "Duplicate scope name '$($name)' defined at line $($extent.line), column $($extent.column) in '$($extent.Filename)'"
		}
		$this.scopes.Add($scope)
		$this.scopeStack.Push($scope.Id)
		$this.scopeAt = $null
		$this.byStart = $null
	}


	[void] EnterNewScope([SourceExtent]$extent) {
		$this.EnterNewScope("", $extent)
	}


	[void] ExitNewScope([SourceExtent]$extent) {
		$id = $this.scopeStack.Pop()
		$scope = $this.GetScopeById($id)
		$scope.endIndex = $extent.Index
		$this.scopeAt = $null
		$scope.EndLine = $extent.Line
		$scope.EndColumn = $extent.Column
		if ($this.scopeStack.Count -eq 0) {
			$this.EnterScope(0)
		}
	}


	[void] EnterScope([int]$startIndex) {
		if ($null -eq $this.byStart) {
			$this.byStart = [System.Collections.Generic.Dictionary[int,object]]::new()
			foreach ($s in $this.scopes) {
				# The first one starting there, as Where-Object found
				if (-not $this.byStart.ContainsKey($s.StartIndex)) { $this.byStart[$s.StartIndex] = $s }
			}
		}
		$scope = $null
		[void]$this.byStart.TryGetValue($startIndex, [ref]$scope)
		$this.scopeStack.Push($scope.Id)
	}


	[void] ExitScope() {
		$null = $this.scopeStack.Pop()
	}


	[int] GetCurrentScope() {
		return $this.scopeStack.Peek()
	}


	# Ids are given in order from 0, so a scope's id is where it is in the list
	[Scope] GetScopeById([int] $id) {
		if ($id -ge 0 -and $id -lt $this.scopes.Count -and $this.scopes[$id].Id -eq $id) {
			return $this.scopes[$id]
		}
		foreach ($s in $this.scopes) { if ($s.Id -eq $id) { return $s } }
		return $null
	}


	# The innermost scope source index is in: the one starting last of those it's in. Looked up in a table
	# of every index (scopes nest, so one starting later is inside: painting in order of start leaves the
	# innermost), built the first time it's asked for after the scopes changed
	[Scope] GetScopeByIndex([int] $index) {
		if ($null -eq $this.scopeAt) {
			$end = 0
			foreach ($s in $this.scopes) { if ($s.EndIndex -gt $end) { $end = $s.EndIndex } }
			$table = [int[]]::new($end + 1)
			[Array]::Fill($table, -1)
			# Of scopes starting at the same index, the one ending first is inside: painted last
			foreach ($s in ($this.scopes | Sort-Object StartIndex, @{ Expression = 'EndIndex'; Descending = $true })) {
				if ($s.EndIndex -ge $s.StartIndex -and $s.StartIndex -ge 0) {
					[Array]::Fill($table, $s.Id, $s.StartIndex, $s.EndIndex - $s.StartIndex + 1)
				}
			}
			$this.scopeAt = $table
		}
		if ($index -lt 0 -or $index -ge $this.scopeAt.Length -or $this.scopeAt[$index] -lt 0) {
			return $null
		}
		return $this.GetScopeById($this.scopeAt[$index])
	}


	[bool] IsVisible([int] $definitionScopeId, [int] $currentScopeId) {
		if ($definitionScopeId -eq $currentScopeId) {
			return $true
		}

		$current = $this.GetScopeById($currentScopeId)
		while ($current -and $current.ParentId -ne 0) {
			if ($current.ParentId -eq $definitionScopeId) {
				return $true
			}
			$current = $this.GetScopeById($current.ParentId)
		}

		return $false
	}

	[string] GetFullyQualifiedName([Scope]$scope) {
		$parts = [System.Collections.Generic.List[string]]::new()

		while ($scope -and $scope.Id -ne 0) {
			if ($scope.Name) {
				$parts.Add($scope.Name)
			}

			$scope = $this.scopes[$scope.ParentId]
		}

		$parts.Reverse()

		return $parts -join '.'
	}


	[object[]] GetScopeTable() {
		$table = foreach ($scope in $this.scopes) {
			$obj = [pscustomobject]@{
				FQName      = $this.GetFullyQualifiedName($scope)
				Id          = $scope.Id
				Name        = $scope.Name
				ParentId    = $scope.ParentId
				StartIndex  = $scope.StartIndex
				EndIndex    = $scope.EndIndex
				StartLine   = $scope.StartLine
				StartColumn = $scope.StartColumn
				EndLine     = $scope.EndLine
				EndColumn   = $scope.EndColumn
				Filename    = $scope.Filename
			}
			$obj.PSObject.TypeNames.Insert(0, 'PSASM.Scope')
			$obj
		}
		return $table
	}
}
