import 'package:dartz/dartz.dart';
import 'package:injectable/injectable.dart';

import '../../../../core/errors/failures.dart';
import '../../../../core/features/feature_gate.dart';
import '../../domain/entities/partner_entity.dart';
import '../../domain/repositories/partner_repository.dart';
import '../datasources/partners_local_data_source.dart';

@LazySingleton(as: PartnerRepository)
class PartnerRepositoryImpl implements PartnerRepository {
  final PartnersLocalDataSource localDataSource;
  final FeatureGate _featureGate;

  PartnerRepositoryImpl(this.localDataSource, this._featureGate);

  @override
  Future<Either<Failure, List<PartnerEntity>>> getPartners() async {
    try {
      final list = await localDataSource.getPartners();
      return Right(list);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> savePartner(PartnerEntity partner) async {
    try {
      if (!await _featureGate.isEnabled(FeatureKeys.partners)) {
        return const Left(CacheFailure('ميزة الشركاء غير مفعّلة'));
      }
      await localDataSource.savePartner(partner);
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> deletePartner(String id) async {
    try {
      await localDataSource.deletePartner(id);
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, ProfitSummary>> getProfitSummary({
    DateTime? from,
    DateTime? to,
    bool includeCollectedInstallments = false,
  }) async {
    try {
      final summary = await localDataSource.getProfitSummary(
        from: from,
        to: to,
        includeCollectedInstallments: includeCollectedInstallments,
      );
      return Right(summary);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, StoreCapitalSnapshot>> computeStoreCapitalSnapshot() async {
    try {
      final snapshot = await localDataSource.computeStoreCapitalSnapshot();
      return Right(snapshot);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> saveCapitalSnapshot(
    StoreCapitalSnapshot snapshot,
  ) async {
    try {
      await localDataSource.saveCapitalSnapshot(snapshot);
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, StoreCapitalSnapshot?>> getSavedCapitalSnapshot() async {
    try {
      final snapshot = await localDataSource.getSavedCapitalSnapshot();
      return Right(snapshot);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, bool>> getIncludeInstallmentProfitSetting() async {
    try {
      final val = await localDataSource.getIncludeInstallmentProfitSetting();
      return Right(val);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> setIncludeInstallmentProfitSetting(
    bool value,
  ) async {
    try {
      await localDataSource.setIncludeInstallmentProfitSetting(value);
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }
}
