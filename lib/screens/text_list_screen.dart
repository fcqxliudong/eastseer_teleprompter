import 'package:flutter/material.dart';
import '../models/text_item.dart';
import '../services/text_storage_service.dart';

enum SortType {
  createTime,
  updateTime,
  title,
  size,
}

enum SortOrder {
  asc,
  desc,
}

class TextListScreen extends StatefulWidget {
  final TextStorageService storageService;
  final String? currentId;

  const TextListScreen({
    super.key,
    required this.storageService,
    this.currentId,
  });

  @override
  State<TextListScreen> createState() => _TextListScreenState();
}

class _TextListScreenState extends State<TextListScreen> {
  List<TextItem> _allTexts = [];
  List<TextItem> _filteredTexts = [];
  Set<String> _selectedIds = {};
  bool _isSelectMode = false;
  bool _isLoading = true;
  
  final TextEditingController _searchController = TextEditingController();
  SortType _sortType = SortType.updateTime;
  SortOrder _sortOrder = SortOrder.desc;
  
  int _currentPage = 0;
  final int _pageSize = 10;
  int get _totalPages => (_filteredTexts.length / _pageSize).ceil();
  int get _startIndex => _currentPage * _pageSize;
  int get _endIndex => (_startIndex + _pageSize).clamp(0, _filteredTexts.length);
  List<TextItem> get _currentPageTexts => 
      _filteredTexts.isEmpty ? [] : _filteredTexts.sublist(_startIndex, _endIndex);

  @override
  void initState() {
    super.initState();
    _loadTexts();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadTexts() async {
    final texts = await widget.storageService.loadAllTexts();
    setState(() {
      _allTexts = texts;
      _isLoading = false;
    });
    _applyFilterAndSort();
  }

  void _applyFilterAndSort() {
    final query = _searchController.text.toLowerCase().trim();
    
    List<TextItem> filtered = _allTexts.where((item) {
      if (query.isEmpty) return true;
      return item.title.toLowerCase().contains(query) ||
             item.content.toLowerCase().contains(query);
    }).toList();

    filtered.sort((a, b) {
      int result = 0;
      switch (_sortType) {
        case SortType.createTime:
          result = a.createdAt.compareTo(b.createdAt);
          break;
        case SortType.updateTime:
          final aTime = a.updatedAt ?? a.createdAt;
          final bTime = b.updatedAt ?? b.createdAt;
          result = aTime.compareTo(bTime);
          break;
        case SortType.title:
          result = a.title.compareTo(b.title);
          break;
        case SortType.size:
          result = a.content.length.compareTo(b.content.length);
          break;
      }
      return _sortOrder == SortOrder.asc ? result : -result;
    });

    setState(() {
      _filteredTexts = filtered;
      if (_currentPage >= _totalPages && _totalPages > 0) {
        _currentPage = _totalPages - 1;
      }
    });
  }

  void _toggleSelectMode() {
    setState(() {
      _isSelectMode = !_isSelectMode;
      if (!_isSelectMode) {
        _selectedIds.clear();
      }
    });
  }

  void _toggleSelect(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _selectAllFiltered() {
    setState(() {
      if (_selectedIds.length == _filteredTexts.length) {
        _selectedIds.clear();
      } else {
        _selectedIds = _filteredTexts.map((t) => t.id).toSet();
      }
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除确认'),
        content: Text('确定要删除选中的 ${_selectedIds.length} 个文本吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      for (final id in _selectedIds) {
        await widget.storageService.deleteText(id);
      }
      await _loadTexts();
      setState(() {
        _selectedIds.clear();
        _isSelectMode = false;
      });
    }
  }

  void _showSortOptions() {
    showModalBottomSheet(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => Material(
          color: Theme.of(context).bottomSheetTheme.backgroundColor,
          child: Container(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '排序方式',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 16),
              ...[
                (SortType.updateTime, '更新时间'),
                (SortType.createTime, '创建时间'),
                (SortType.title, '标题'),
                (SortType.size, '内容大小'),
              ].map((item) => ListTile(
                title: Text(item.$2),
                leading: Radio<SortType>(
                  value: item.$1,
                  groupValue: _sortType,
                  onChanged: (value) {
                    setState(() {
                      _sortType = value!;
                    });
                    _applyFilterAndSort();
                    Navigator.pop(context);
                  },
                ),
                onTap: () {
                  setState(() {
                    _sortType = item.$1;
                  });
                  _applyFilterAndSort();
                  Navigator.pop(context);
                },
              )),
              const Divider(),
              ListTile(
                title: const Text('升序'),
                leading: Radio<SortOrder>(
                  value: SortOrder.asc,
                  groupValue: _sortOrder,
                  onChanged: (value) {
                    setState(() {
                      _sortOrder = value!;
                    });
                    _applyFilterAndSort();
                    Navigator.pop(context);
                  },
                ),
                onTap: () {
                  setState(() {
                    _sortOrder = SortOrder.asc;
                  });
                  _applyFilterAndSort();
                  Navigator.pop(context);
                },
              ),
              ListTile(
                title: const Text('降序'),
                leading: Radio<SortOrder>(
                  value: SortOrder.desc,
                  groupValue: _sortOrder,
                  onChanged: (value) {
                    setState(() {
                      _sortOrder = value!;
                    });
                    _applyFilterAndSort();
                    Navigator.pop(context);
                  },
                ),
                onTap: () {
                  setState(() {
                    _sortOrder = SortOrder.desc;
                  });
                  _applyFilterAndSort();
                  Navigator.pop(context);
                },
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: _isSelectMode
            ? Text('已选 ${_selectedIds.length} 项')
            : Text('文本列表 (${_filteredTexts.length})'),
        actions: [
          if (_isSelectMode) ...[
            IconButton(
              icon: const Icon(Icons.select_all),
              onPressed: _selectAllFiltered,
              tooltip: '全选所有',
            ),
            IconButton(
              icon: const Icon(Icons.delete),
              onPressed: _selectedIds.isEmpty ? null : _deleteSelected,
              tooltip: '删除选中',
            ),
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: _toggleSelectMode,
              tooltip: '取消选择',
            ),
          ] else ...[
            IconButton(
              icon: const Icon(Icons.sort),
              onPressed: _showSortOptions,
              tooltip: '排序',
            ),
            IconButton(
              icon: const Icon(Icons.checklist),
              onPressed: _toggleSelectMode,
              tooltip: '多选',
            ),
          ],
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _buildSearchBar(),
                Expanded(child: _buildList()),
                if (_totalPages > 1) _buildPagination(),
              ],
            ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: '搜索标题或内容...',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _searchController.clear();
                    _applyFilterAndSort();
                  },
                )
              : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          filled: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        ),
        onChanged: (_) => _applyFilterAndSort(),
      ),
    );
  }

  Widget _buildList() {
    if (_filteredTexts.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inbox_outlined, size: 64, color: Colors.grey[400]),
            const SizedBox(height: 16),
            Text(
              _searchController.text.isEmpty ? '暂无文本' : '未找到匹配的文本',
              style: TextStyle(color: Colors.grey[600]),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      itemCount: _currentPageTexts.length,
      itemBuilder: (context, index) {
        final item = _currentPageTexts[index];
        final isSelected = _selectedIds.contains(item.id);
        final isCurrent = item.id == widget.currentId;
        final lineCount = item.content.split('\n').where((l) => l.trim().isNotEmpty).length;

        return ListTile(
          selected: isCurrent && !_isSelectMode,
          leading: _isSelectMode
              ? Checkbox(
                  value: isSelected,
                  onChanged: (_) => _toggleSelect(item.id),
                )
              : Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: Text(
                      '${_startIndex + index + 1}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: isCurrent
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
          title: Text(
            item.title,
            style: TextStyle(
              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '$lineCount 行 · ${item.content.length} 字',
            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
          trailing: _isSelectMode
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isCurrent)
                      Icon(
                        Icons.check_circle,
                        color: Theme.of(context).colorScheme.primary,
                        size: 20,
                      ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      iconSize: 20,
                      color: Colors.red[400],
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('删除确认'),
                            content: Text('确定要删除"${item.title}"吗？'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('取消'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(context, true),
                                style: TextButton.styleFrom(foregroundColor: Colors.red),
                                child: const Text('删除'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed == true) {
                          await widget.storageService.deleteText(item.id);
                          await _loadTexts();
                        }
                      },
                    ),
                  ],
                ),
          onTap: () {
            if (_isSelectMode) {
              _toggleSelect(item.id);
            } else {
              Navigator.pop(context, item);
            }
          },
          onLongPress: () {
            if (!_isSelectMode) {
              _toggleSelectMode();
              _toggleSelect(item.id);
            }
          },
        );
      },
    );
  }

  Widget _buildPagination() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            icon: const Icon(Icons.first_page),
            onPressed: _currentPage == 0 ? null : () => setState(() => _currentPage = 0),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: _currentPage == 0 ? null : () => setState(() => _currentPage--),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              '${_currentPage + 1} / $_totalPages',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: _currentPage >= _totalPages - 1 ? null : () => setState(() => _currentPage++),
          ),
          IconButton(
            icon: const Icon(Icons.last_page),
            onPressed: _currentPage >= _totalPages - 1 ? null : () => setState(() => _currentPage = _totalPages - 1),
          ),
        ],
      ),
    );
  }
}
