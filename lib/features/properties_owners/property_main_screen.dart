import 'operations_screen.dart';
import 'package:flutter/material.dart';
import '../../core/app_theme.dart';
import 'package:provider/provider.dart';
import '../../providers/property_provider.dart';
import 'owners_screen.dart';
import 'properties_screen.dart';

class PropertyMainScreen extends StatefulWidget {
  const PropertyMainScreen({super.key});

  @override
  State<PropertyMainScreen> createState() => _PropertyMainScreenState();
}

class _PropertyMainScreenState extends State<PropertyMainScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<PropertyProvider>(context, listen: false).loadInitialData();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TabBar(
          controller: _tabController,
          labelColor: AppPalette.navy,
          unselectedLabelColor: Colors.grey,
          tabs: const [
            Tab(text: 'العقارات والوحدات'),
            Tab(text: 'الملاك'),
            Tab(text: 'الصيانة'),
            Tab(text: 'أرشيف المستندات'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: const [
              PropertiesScreen(),
              OwnersScreen(),
              OperationsScreen(archive: false),
              OperationsScreen(archive: true),
            ],
          ),
        ),
      ],
    );
  }
}
