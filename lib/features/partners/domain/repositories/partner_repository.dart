import 'package:dartz/dartz.dart';
import '../../../../core/errors/failures.dart';
import '../../data/datasources/partners_local_data_source.dart';
import '../entities/partner_entity.dart';

abstract class PartnerRepository {
  Future<Either<Failure, List<PartnerEntity>>> getPartners();
  Future<Either<Failure, void>> savePartner(PartnerEntity partner);
  Future<Either<Failure, void>> deletePartner(String id);
  Future<Either<Failure, ProfitSummary>> getProfitSummary({
    DateTime? from,
    DateTime? to,
    bool includeCollectedInstallments = false,
  });
  Future<Either<Failure, StoreCapitalSnapshot>> computeStoreCapitalSnapshot();
  Future<Either<Failure, void>> saveCapitalSnapshot(StoreCapitalSnapshot snapshot);
  Future<Either<Failure, StoreCapitalSnapshot?>> getSavedCapitalSnapshot();
  Future<Either<Failure, bool>> getIncludeInstallmentProfitSetting();
  Future<Either<Failure, void>> setIncludeInstallmentProfitSetting(bool value);
}

